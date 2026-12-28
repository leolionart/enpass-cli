import CompanionCore
import SwiftUI

enum SettingsTab: CaseIterable, Identifiable {
    case general, security, vault, sync, shortcuts, browser, agent, access, about

    var id: Self { self }

    static let groups: [(title: String, tabs: [SettingsTab])] = [
        ("Ứng dụng", [.general, .access]), ("Vault", [.vault, .security, .sync]),
        ("Lấy mật khẩu", [.shortcuts, .browser, .agent]), ("", [.about]),
    ]

    var title: String {
        switch self {
        case .general: return "Chung"
        case .security: return "Khóa và bảo mật"
        case .vault: return "Vault và sao lưu"
        case .sync: return "Đồng bộ"
        case .shortcuts: return "Điền và phím tắt"
        case .browser: return "Trình duyệt"
        case .agent: return "Agent"
        case .access: return "Quyền macOS"
        case .about: return "Giới thiệu"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .security: return "lock.fill"
        case .vault: return "externaldrive.fill"
        case .sync: return "arrow.triangle.2.circlepath"
        case .shortcuts: return "keyboard.fill"
        case .browser: return "globe"
        case .agent: return "terminal.fill"
        case .access: return "checkmark.shield.fill"
        case .about: return "info"
        }
    }

    var color: Color {
        switch self {
        case .general, .about: return .gray
        case .security: return .orange
        case .vault: return .indigo
        case .sync: return .teal
        case .shortcuts: return .purple
        case .browser: return .blue
        case .agent: return Color(white: 0.3)
        case .access: return .green
        }
    }
}

/// Every page of the settings window, chosen in a sidebar like that of System Settings.
struct SettingsView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel
    @ObservedObject var sync: SyncModel
    @ObservedObject var browsers: BrowserModel

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding<SettingsTab?>(get: { main.settingsTab }, set: { if let tab = $0 { main.settingsTab = tab } })) {
                ForEach(SettingsTab.groups, id: \.title) { group in
                    Section(group.title) { ForEach(group.tabs, content: row) }
                }
            }
            .listStyle(.sidebar)
            .frame(minWidth: 215)
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 215, ideal: 225, max: 260)
        } detail: {
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(main.settingsTab.title)
        }
    }

    private func row(_ tab: SettingsTab) -> some View {
        HStack(spacing: 8) {
            SymbolTile(name: tab.symbol, color: tab.color, size: 22)
            Text(tab.title)
            Spacer(minLength: 4)
            if let problem = problem(tab) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).help(problem).accessibilityLabel(problem)
            }
        }
        .padding(.vertical, 2)
        .tag(tab)
    }

    @ViewBuilder private var page: some View {
        switch main.settingsTab {
        case .general: GeneralPage(app: app, main: main)
        case .security: SecurityPage(app: app, main: main)
        case .vault: VaultPage(app: app, main: main)
        case .sync: SyncPage(sync: sync, app: app, main: main)
        case .shortcuts: ShortcutsPage(app: app, main: main)
        case .browser: BrowserPage(browsers: browsers, autoFill: main.autoFill)
        case .agent: AgentPage(app: app, main: main)
        case .access: AccessPage(app: app, main: main, autoFill: main.autoFill)
        case .about: AboutPage(app: app)
        }
    }

    /// What on a page waits for the user, shown next to its name.
    private func problem(_ tab: SettingsTab) -> String? {
        switch tab {
        case .general: return main.loginNeedsApproval ? "macOS chưa cho mở cùng máy" : nil
        case .vault: return main.vaultStatus == .missing ? "Không tìm thấy vault" : nil
        case .access: return main.vaultStatus == .denied || !main.accessibility ? "Còn thiếu quyền" : nil
        case .sync:
            if sync.failed { return "Lần đồng bộ gần nhất bị lỗi" }
            if sync.pending != nil { return "Có thay đổi chờ bạn đồng ý" }
            return sync.file != nil && !sync.isForThisVault ? "File được chọn cho vault khác" : nil
        case .shortcuts: return !main.shortcutWorks && main.recording == nil ? "Phím mở panel đang bị chỗ khác dùng" : nil
        case .browser: return browsers.link.present.contains { browsers.state($0) == .outdated } ? "Extension đang chạy bản cũ" : nil
        case .agent: return main.agentProblem.isEmpty ? nil : "Agent không gọi được app"
        case .security, .about: return nil
        }
    }
}

// MARK: pieces shared by the pages

/// The first row of a page: how things stand, and the one thing to do about it.
struct Headline<Actions: View>: View {
    let symbol: String
    let color: Color
    let title: String
    let text: String
    var busy = false
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 14) {
            SymbolTile(name: symbol, color: color, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if busy { ProgressView().controlSize(.small) }
            actions
        }
        .padding(.vertical, 4)
    }
}

/// Something that is in order, needs the user, or is up to them.
struct StateRow<Actions: View>: View {
    enum State { case done, needed, optional }

    let state: State
    let title: String
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: state == .done ? "checkmark.circle.fill" : state == .needed ? "exclamationmark.circle.fill" : "circle.dashed")
                .font(.title2)
                .foregroundStyle(state == .done ? Color.green : state == .needed ? .orange : .secondary)
                .frame(width: 26)
                .accessibilityLabel(state == .done ? "Đã xong" : state == .needed ? "Cần làm" : "Tùy chọn")
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            actions
        }
        .padding(.vertical, 2)
    }
}

/// A line that says something went wrong.
struct Warning: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }
}
