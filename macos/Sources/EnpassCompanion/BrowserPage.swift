import AppKit
import CompanionCore
import SwiftUI

/// Connecting browsers: a small file tells each one where the helper is, and the extension is loaded from a folder.
final class BrowserModel: ObservableObject {
    @Published private(set) var notice = ""
    @Published private var versions = Settings.browserVersions
    let link: BrowserLink
    /// Outside the app, where the browser's folder dialog can reach it and updates keep its place.
    let folder: URL

    init(home: URL, helper: URL) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        link = BrowserLink(support: support, helper: helper)
        folder = home.appendingPathComponent("ChromeExtension")
    }

    enum State { case off, waiting, outdated, working }

    func state(_ browser: BrowserLink.Browser) -> State {
        guard link.isConnected(browser) else { return .off }
        guard let version = versions.first(where: { browser.isPeer($0.key) })?.value else { return .waiting }
        // the store may be ahead of the copy in the app
        return version.compare(installedVersion() ?? "", options: .numeric) == .orderedAscending ? .outdated : .working
    }

    /// The extension in this browser reached the app.
    func heard(from name: String, version: String?) {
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
                versions = versions.filter { !browser.isPeer($0.key) }
                Settings.browserVersions = versions
                notice = "Đã ngắt \(browser.name)."
            } else {
                try copyExtension()
                try link.connect(browser)
                notice = "Đã kết nối \(browser.name). Còn bước 2: nạp extension trong \(browser.name)."
            }
        } catch {
            notice = error.localizedDescription
        }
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
        case .working: return "checkmark.circle.fill"
        }
    }

    private static func color(_ state: BrowserModel.State) -> Color {
        switch state {
        case .off: return .primary
        case .waiting, .outdated: return .orange
        case .working: return .green
        }
    }

    private static func text(_ state: BrowserModel.State) -> String {
        switch state {
        case .off: return "Chưa kết nối"
        case .waiting: return "Đã kết nối, đang chờ extension (bước 2)"
        case .outdated: return "Extension đang chạy bản cũ, hãy bấm tải lại ở chrome://extensions"
        case .working: return "Extension đang hoạt động"
        }
    }

    var body: some View {
        Form {
            if AutoFillModel.isAvailable { AutoFillSection(autoFill: autoFill) }
            Section("1. Kết nối trình duyệt") {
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
            Section("2. Cài extension") {
                Text("Mở chrome://extensions trong trình duyệt, bật Developer mode, rồi kéo thư mục extension vào trang đó. Đã nạp bản cũ thì chỉ cần bấm nút tải lại của extension.")
                HStack {
                    Spacer()
                    Button("Hiện thư mục extension") { browsers.showFolder() }
                }
            }
            Section("3. Dùng") {
                Text("Bấm vào ô đăng nhập: danh sách tài khoản hiện ngay dưới ô, chọn bằng chuột hoặc ↑ ↓ ↩. Hoặc bấm ⇧⌘L để điền ngay (đổi phím ở chrome://extensions/shortcuts). Lần đầu app hỏi cho phép trình duyệt đó.")
                Text("Để trình duyệt thôi hỏi lưu mật khẩu: bấm nút Enpass Companion trên thanh công cụ rồi tick “Dùng thay trình quản lý mật khẩu của trình duyệt”.")
                Text("Nếu thấy hai danh sách chồng nhau, hãy tắt extension của Enpass ở chrome://extensions.")
            }
        }
        .formStyle(.grouped)
    }
}
