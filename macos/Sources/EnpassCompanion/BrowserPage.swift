import AppKit
import CompanionCore
import SwiftUI

/// Connecting browsers: a small file tells each one where the helper is, and the extension is loaded from a folder.
final class BrowserModel: ObservableObject {
    @Published private(set) var notice = ""
    @Published private var versions = Settings.browserVersions
    @Published private var fromStore = Settings.storeBrowsers
    let link: BrowserLink
    /// Outside the app, where the browser's folder dialog can reach it and updates keep its place.
    let folder: URL

    init(home: URL, helper: URL) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        link = BrowserLink(support: support, helper: helper)
        folder = home.appendingPathComponent("ChromeExtension")
    }

    enum State { case off, waiting, outdated, working, workingFromStore }

    func state(_ browser: BrowserLink.Browser) -> State {
        guard link.isConnected(browser) else { return .off }
        guard let (name, version) = versions.first(where: { browser.isPeer($0.key) }) else { return .waiting }
        // the store updates its copy itself, after a review: being behind is nothing the user can change
        if fromStore.contains(name) { return .workingFromStore }
        return version.compare(installedVersion() ?? "", options: .numeric) == .orderedAscending ? .outdated : .working
    }

    /// The extension in this browser reached the app.
    func heard(from name: String, version: String?, store: Bool) {
        if fromStore.contains(name) != store {
            if store { fromStore.insert(name) } else { fromStore.remove(name) }
            Settings.storeBrowsers = fromStore
        }
        let version = version ?? versions[name] ?? ""
        guard versions[name] != version else { return }
        versions[name] = version
        Settings.browserVersions = versions
    }

    /// Of the files the browser loads.
    func installedVersion() -> String? {
        struct Manifest: Decodable { let version: String }
        return (try? JSONDecoder().decode(Manifest.self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json"))))?.version
    }

    func toggle(_ browser: BrowserLink.Browser) {
        do {
            if link.isConnected(browser) {
                try link.disconnect(browser)
                Settings.declinedBrowsers.insert(browser.id)
                versions = versions.filter { !browser.isPeer($0.key) }
                Settings.browserVersions = versions
                notice = "Đã ngắt \(browser.name)."
            } else {
                try connect(browser)
                notice = "Đã kết nối \(browser.name)."
            }
        } catch {
            notice = error.localizedDescription
        }
        objectWillChange.send()
    }

    private func connect(_ browser: BrowserLink.Browser) throws {
        try link.connect(browser)
        Settings.declinedBrowsers.remove(browser.id)
    }

    /// The extension could not reach the app and opened it. `name` is the app that did, when macOS says so.
    func askedToConnect(by name: String?) {
        connectNew()
        // any website can open this address, so a browser that was disconnected comes back only with a yes
        guard let name, let browser = link.present.first(where: { $0.isPeer(name) }), !link.isConnected(browser) else { return }
        let alert = NSAlert()
        alert.messageText = "Kết nối lại \(browser.name)?"
        alert.informativeText = "Extension Companion for Enpass trong \(browser.name) đang xin nối với app này."
        alert.addButton(withTitle: "Kết nối")
        alert.addButton(withTitle: "Không")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { try connect(browser) } catch { notice = error.localizedDescription }
        objectWillChange.send()
    }

    /// So the extension works as soon as it is installed.
    private func connectNew() {
        link.connectNew(except: Settings.declinedBrowsers)
        objectWillChange.send()
    }

    func showFolder() {
        do {
            try copyExtension()
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } catch {
            notice = error.localizedDescription
        }
    }

    /// After an update of the app, so the browser picks up the matching extension.
    func refreshExtension() {
        link.refresh()
        connectNew()
        if FileManager.default.fileExists(atPath: folder.path) { try? copyExtension() }
    }

    private func copyExtension() throws {
        guard let source = Bundle.main.url(forResource: "ChromeExtension", withExtension: nil) else {
            throw HelperError("Bản app này không kèm extension. Hãy cài bằng build-app.sh.")
        }
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in try files.contentsOfDirectory(atPath: source.path) {
            try Data(contentsOf: source.appendingPathComponent(name)).write(to: folder.appendingPathComponent(name), options: .atomic)
        }
    }
}

struct BrowserPage: View {
    @ObservedObject var browsers: BrowserModel
    @ObservedObject var autoFill: AutoFillModel

    private static func symbol(_ state: BrowserModel.State) -> String {
        switch state {
        case .off: return "circle"
        case .waiting: return "hourglass.circle"
        case .outdated: return "arrow.clockwise.circle"
        case .working, .workingFromStore: return "checkmark.circle.fill"
        }
    }

    private static func color(_ state: BrowserModel.State) -> Color {
        switch state {
        case .off: return .primary
        case .waiting, .outdated: return .orange
        case .working, .workingFromStore: return .green
        }
    }

    private static func text(_ state: BrowserModel.State) -> String {
        switch state {
        case .off: return "Chưa kết nối"
        case .waiting: return "Sẵn sàng, đang chờ extension"
        case .outdated: return "Extension đang chạy bản cũ, hãy bấm tải lại ở chrome://extensions"
        case .working: return "Extension đang hoạt động"
        case .workingFromStore: return "Extension từ Chrome Web Store đang hoạt động, tự cập nhật"
        }
    }

    var body: some View {
        Form {
            if AutoFillModel.isAvailable { AutoFillSection(autoFill: autoFill) }
            Section("Trình duyệt trên máy này") {
                if browsers.link.present.isEmpty { Text("Không thấy trình duyệt nào dùng được extension Chrome.").foregroundStyle(.secondary) }
                ForEach(browsers.link.present) { browser in
                    let state = browsers.state(browser)
                    LabeledContent {
                        Button(state == .off ? "Kết nối" : "Ngắt") { browsers.toggle(browser) }
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(browser.name)
                                Text(Self.text(state)).font(.callout).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: Self.symbol(state)).foregroundStyle(Self.color(state))
                        }
                    }
                }
                if !browsers.notice.isEmpty { Text(browsers.notice).foregroundStyle(.secondary) }
            }
            Section("Cài extension") {
                Text("Cài extension xong, nó tự mở trang kết nối. App hiện mã 6 số, gõ mã đó vào trình duyệt là dùng được.")
                Link("Mở Chrome Web Store", destination: BrowserExtension.store)
                Text("Hoặc chạy bản kèm theo app: mở chrome://extensions trong trình duyệt, bật Developer mode, rồi kéo thư mục extension vào trang đó. Đã nạp bản cũ thì chỉ cần bấm nút tải lại của extension.")
                HStack {
                    Spacer()
                    Button("Hiện thư mục extension") { browsers.showFolder() }
                }
            }
            Section("Dùng") {
                Text("Bấm vào ô đăng nhập: danh sách tài khoản hiện ngay dưới ô, chọn bằng chuột hoặc ↑ ↓ ↩. Hoặc bấm ⇧⌘L để điền ngay (đổi phím ở chrome://extensions/shortcuts).")
                Text("Để trình duyệt thôi hỏi lưu mật khẩu: bấm nút Enpass Companion trên thanh công cụ rồi tick “Dùng thay trình quản lý mật khẩu của trình duyệt”.")
                Text("Nếu thấy hai danh sách chồng nhau, hãy tắt extension của Enpass ở chrome://extensions.")
            }
        }
        .formStyle(.grouped)
    }
}
