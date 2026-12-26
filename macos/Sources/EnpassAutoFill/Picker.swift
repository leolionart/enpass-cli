import CompanionCore
import SwiftUI

/// Leads from a locked vault, or an app that is not running, to one chosen entry.
final class PickerModel: ObservableObject {
    enum Stage { case waiting, notRunning, locked, ready }

    typealias Send = (AutoFillRequest, @escaping (AutoFillReply) -> Void) -> Void

    @Published private(set) var stage = Stage.waiting
    @Published private(set) var items: [AutoFillReply.Entry] = []
    @Published private(set) var message = ""
    /// Saved for something else: filled only after the user has seen for what.
    @Published private(set) var doubtful: AutoFillReply.Entry?
    @Published var selection = 0
    @Published var query = "" { didSet { if query != oldValue { find() } } }
    private(set) var field = AutoFillRequest.Field.password
    private(set) var sites: [String] = []

    private let send: Send
    private let launch: () -> Void
    private let finish: (AutoFillRequest.Field, String, String) -> Void
    let cancel: () -> Void
    private var chosen: String?
    private var askedToUnlock = false
    private var filling = false
    /// The rows still belong to what was typed before.
    private var stale = false
    private var timer: Timer?
    /// Answers to anything but the latest search are dropped.
    private var round = 0

    init(send: @escaping Send, launch: @escaping () -> Void,
         finish: @escaping (AutoFillRequest.Field, String, String) -> Void, cancel: @escaping () -> Void) {
        self.send = send
        self.launch = launch
        self.finish = finish
        self.cancel = cancel
    }

    /// What is asking, as the user knows it.
    var place: String { sites.lazy.compactMap(Matching.host(of:)).first ?? "" }

    func start(_ field: AutoFillRequest.Field, sites: [String], chosen: String? = nil) {
        self.field = field
        self.sites = sites
        self.chosen = chosen
        look()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in self?.look() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        round += 1
    }

    /// Repeated until the vault is open.
    private func look() {
        guard stage != .ready else { return }
        send(AutoFillRequest(action: "status")) { [weak self] reply in
            guard let self, self.stage != .ready else { return }
            if reply.ok { return self.opened() }
            switch reply.code {
            case "not_running":
                self.stage = .notRunning
            case "locked":
                self.stage = .locked
                if !self.askedToUnlock { self.unlock() }
            default:
                self.stage = .waiting
                self.message = reply.error ?? ""
            }
        }
    }

    private func opened() {
        timer?.invalidate()
        stage = .ready
        message = ""
        if let chosen { fill(chosen) } else { find() }
    }

    func unlock() {
        askedToUnlock = true
        send(AutoFillRequest(action: "unlock")) { _ in }
    }

    func openApp() {
        if stage == .notRunning { launch() } else { send(AutoFillRequest(action: "open")) { _ in } }
    }

    private func find() {
        guard stage == .ready else { return }
        round += 1
        stale = true
        let current = round
        let isSearch = !query.trimmingCharacters(in: .whitespaces).isEmpty
        send(AutoFillRequest(action: isSearch ? "search" : "list", sites: sites, field: field, query: isSearch ? query : nil)) { [weak self] reply in
            guard let self, self.round == current else { return }
            self.stale = false
            if self.relocked(reply) { return }
            self.items = reply.items ?? []
            self.selection = 0
            if let error = reply.error { self.message = error }
        }
    }

    func move(_ offset: Int) {
        if !items.isEmpty { selection = (selection + offset + items.count) % items.count }
    }

    func choose(_ entry: AutoFillReply.Entry) {
        if entry.other { doubtful = entry } else { fill(entry.uuid) }
    }

    func chooseSelected() {
        if doubtful == nil, !stale, items.indices.contains(selection) { choose(items[selection]) }
    }

    func confirm() {
        if let doubtful { fill(doubtful.uuid, confirmed: true) }
    }

    func back() { doubtful = nil }

    private func fill(_ uuid: String, confirmed: Bool? = nil) {
        guard !filling else { return }
        filling = true
        message = ""
        send(AutoFillRequest(action: "fill", sites: sites, field: field, uuid: uuid, confirmed: confirmed)) { [weak self] reply in
            guard let self else { return }
            self.filling = false
            if reply.ok, let value = reply.value { return self.finish(self.field, reply.login ?? "", value) }
            if self.relocked(reply) { return }
            // the suggestion is out of date: let the user choose
            self.chosen = nil
            self.doubtful = nil
            self.message = reply.error ?? "Không điền được."
            self.find()
        }
    }

    /// The vault can lock, or the app quit, while the list is open.
    private func relocked(_ reply: AutoFillReply) -> Bool {
        guard ["locked", "not_running"].contains(reply.code) else { return false }
        items = []
        doubtful = nil
        stage = reply.code == "locked" ? .locked : .notRunning
        askedToUnlock = true // not by itself this time
        start(field, sites: sites, chosen: chosen)
        return true
    }
}

struct PickerView: View {
    @ObservedObject var picker: PickerModel
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(picker.field == .totp ? "Chọn mã OTP" : "Chọn mật khẩu").font(.headline)
                if !picker.place.isEmpty { Text("cho \(picker.place)").foregroundStyle(.secondary) }
            }
            if let entry = picker.doubtful {
                doubt(entry)
            } else {
                switch picker.stage {
                case .waiting: notice("hourglass", "Đang kết nối với Enpass Companion…")
                case .notRunning: notice("power", "Enpass Companion chưa chạy.")
                case .locked: notice("lock.fill", "Vault đang khóa.")
                case .ready: list
                }
            }
            if !picker.message.isEmpty { Text(picker.message).font(.callout).foregroundStyle(.orange) }
            buttons
        }
        .padding(16)
        .frame(width: 420, height: 440)
    }

    private func notice(_ symbol: String, _ text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func doubt(_ entry: AutoFillReply.Entry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Mục này không được lưu cho nơi đang hỏi", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("Mục: \(entry.title)")
            Text("Tài khoản: \(entry.login.isEmpty ? "không có" : entry.login)")
            Text("Lưu cho: \(entry.host.isEmpty ? "không có địa chỉ" : entry.host)")
            Text("Đang hỏi: \(picker.place.isEmpty ? "macOS không cho biết" : picker.place)")
            Text("Chỉ điền khi bạn tin nơi đang hỏi.").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var list: some View {
        VStack(spacing: 8) {
            TextField("Tìm trong toàn bộ vault", text: $picker.query)
                .textFieldStyle(.roundedBorder)
                .focused($searching)
                .onAppear { searching = true }
                .onSubmit { picker.chooseSelected() }
                .onKeyPress(.downArrow) { picker.move(1); return .handled }
                .onKeyPress(.upArrow) { picker.move(-1); return .handled }
            if picker.items.isEmpty {
                notice("magnifyingglass", picker.query.isEmpty ? "Không có mục nào lưu cho nơi này. Hãy tìm trong vault." : "Không tìm thấy mục nào.")
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(picker.items.enumerated()), id: \.element.id) { index, entry in
                                Button { picker.choose(entry) } label: { row(entry, selected: index == picker.selection) }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(index == picker.selection ? .isSelected : [])
                            }
                        }
                    }
                    .onChange(of: picker.selection) { _, index in
                        if picker.items.indices.contains(index) { scroll.scrollTo(picker.items[index].id) }
                    }
                }
            }
        }
    }

    private func row(_ entry: AutoFillReply.Entry, selected: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).lineLimit(1)
                Text(entry.login.isEmpty ? "không có tài khoản" : entry.login).font(.callout).lineLimit(1).opacity(0.75)
            }
            Spacer()
            if entry.other { Image(systemName: "exclamationmark.triangle").accessibilityLabel("Lưu cho nơi khác") }
            Text(entry.host).font(.callout).lineLimit(1).truncationMode(.head).opacity(0.75)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .foregroundStyle(selected ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
        .background(selected ? Color(nsColor: .selectedContentBackgroundColor) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }

    private var buttons: some View {
        HStack {
            Button("Hủy", role: .cancel) { picker.cancel() }.keyboardShortcut(.cancelAction)
            Spacer()
            if picker.doubtful != nil {
                Button("Vẫn điền") { picker.confirm() }
                Button("Quay lại") { picker.back() }.keyboardShortcut(.defaultAction)
            } else {
                switch picker.stage {
                case .waiting: EmptyView()
                case .notRunning: Button("Mở Enpass Companion") { picker.openApp() }.keyboardShortcut(.defaultAction)
                case .locked:
                    Button("Mở Enpass Companion") { picker.openApp() }
                    Button("Mở khóa") { picker.unlock() }.keyboardShortcut(.defaultAction)
                case .ready:
                    Button("Điền") { picker.chooseSelected() }.disabled(picker.items.isEmpty)
                }
            }
        }
    }
}
