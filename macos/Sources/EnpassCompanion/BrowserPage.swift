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
        guard Dialog(picture: .app(browser.name, badge: "link"), title: "Kết nối lại \(browser.name)?",
                     text: "Extension Companion for Enpass trong \(browser.name) đang xin nối với app này.",
                     buttons: [.init(title: "Không"), .init(title: "Kết nối")], onReturn: 1, onEscape: 0).ask().button == 1 else { return }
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

    private static func text(_ state: BrowserModel.State) -> String {
        switch state {
        case .off: return "Chưa kết nối"
        case .waiting: return "Sẵn sàng, đang chờ extension"
        case .outdated: return "Extension đang chạy bản cũ, hãy bấm tải lại ở chrome://extensions"
        case .working: return "Extension đang hoạt động"
        case .workingFromStore: return "Extension từ Chrome Web Store, tự cập nhật"
        }
    }

    var body: some View {
        Form {
            Section { headline }
            if !browsers.link.present.isEmpty {
                Section("Trình duyệt trên máy này") {
                    ForEach(browsers.link.present) { browser in
                        let state = browsers.state(browser)
                        StateRow(state: state == .off ? .optional : state == .waiting || state == .outdated ? .needed : .done,
                                 title: browser.name, text: Self.text(state)) {
                            Button(state == .off ? "Kết nối" : "Ngắt") { browsers.toggle(browser) }
                        }
                    }
                    if !browsers.notice.isEmpty { Text(browsers.notice).font(.callout).foregroundStyle(.secondary) }
                }
            }
            if AutoFillModel.isAvailable { AutoFillSection(autoFill: autoFill) }
            Section {
                LabeledContent {
                    Link("Mở", destination: BrowserExtension.store)
                } label: {
                    Text("Từ Chrome Web Store")
                    Text("Tự cập nhật. Cài xong, app hiện mã 6 số để bạn gõ vào trình duyệt.")
                }
                LabeledContent {
                    Button("Hiện thư mục") { browsers.showFolder() }
                } label: {
                    Text("Bản kèm theo app")
                    Text("Mở chrome://extensions, bật Developer mode rồi kéo thư mục vào. Đã nạp bản cũ thì chỉ cần bấm tải lại.")
                }
            } header: {
                Text("Cài extension")
            } footer: {
                Text("Chỉ cài một trong hai.")
            }
            Section("Mẹo") {
                tip("cursorarrow.click", "Bấm vào ô đăng nhập để chọn tài khoản, hoặc bấm ⇧⌘L để điền ngay.")
                tip("bell.slash", "Trình duyệt cứ hỏi lưu mật khẩu: bấm nút Enpass Companion trên thanh công cụ, tick “Dùng thay trình quản lý mật khẩu của trình duyệt”.")
                tip("square.on.square", "Thấy hai danh sách chồng nhau: tắt extension của Enpass ở chrome://extensions.")
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var headline: some View {
        let states = browsers.link.present.map { ($0.name, browsers.state($0)) }
        let working = states.filter { $0.1 == .working || $0.1 == .workingFromStore }.map(\.0)
        if states.isEmpty {
            Headline(symbol: "globe", color: .gray, title: "Không thấy trình duyệt phù hợp",
                     text: "Extension chạy trên Chrome, Arc, Dia, Brave và Edge.") {}
        } else if let old = states.first(where: { $0.1 == .outdated }) {
            Headline(symbol: "arrow.clockwise", color: .orange, title: "\(old.0) đang chạy extension bản cũ", text: "Mở chrome://extensions rồi bấm tải lại.") {}
        } else if working.isEmpty {
            Headline(symbol: "puzzlepiece.extension.fill", color: .orange, title: "Chưa có extension nào hoạt động",
                     text: "Cài extension để điền mật khẩu, mã OTP và passkey ngay trên trang.") {
                Link("Cài extension", destination: BrowserExtension.store)
            }
        } else {
            Headline(symbol: "checkmark", color: .green, title: "Extension đang hoạt động", text: working.joined(separator: ", ")) {}
        }
    }

    private func tip(_ symbol: String, _ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: symbol).foregroundStyle(.secondary) }
    }
}
