import AppKit
import CompanionCore
import SwiftUI

/// The first run: from no vault at all to an open one. It ends once and does not come back unless asked for.
final class WelcomeModel: ObservableObject {
    @Published private(set) var active = !Settings.welcomed { didSet { watch() } }
    /// Whether they said they use Enpass already; nil before the answer.
    @Published private(set) var usesEnpass: Bool?
    @Published private(set) var enpass: URL?
    @Published private(set) var found = false
    @Published private(set) var problem = ""
    weak var main: MainModel? { didSet { look(quietly: true) } }
    private var poll: Timer?

    init() {
        // kept now: reading the vault on the way must not count as having been through this
        Settings.welcomed = !active
        // in the middle of the permissions, for which the app was opened again
        if Settings.isGranting { usesEnpass = true }
        watch()
    }

    var step: WelcomeStep {
        WelcomeStep.current(answered: usesEnpass != nil, found: found, readable: main?.vaultStatus == .ready, unlocked: main?.app.unlocked == true)
    }

    func start() {
        usesEnpass = false
        problem = ""
        active = true
    }

    func answer(usesEnpass: Bool) {
        self.usesEnpass = usesEnpass
        look()
    }

    func back() {
        usesEnpass = nil
        problem = ""
    }

    func finish() {
        Settings.welcomed = true
        active = false
    }

    private func watch() {
        poll?.invalidate()
        poll = nil
        guard active else { return }
        look()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.look() }
        timer.tolerance = 0.5
        poll = timer
    }

    /// Only whether things are there. Reading the vault would make macOS ask before the user knows why.
    func look(quietly: Bool = false) {
        guard active else { return }
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: EnpassApp.identifier)
        if app != enpass { enpass = app }
        let here = main?.vaultFolder.map(VaultLocation.exists) ?? false
        guard here != found else { return }
        let waiting = step == .create
        found = here
        if here, waiting, !quietly {
            // Enpass is in front and may still have something to finish there, so only call for attention
            Toast.show("Đã thấy vault", detail: "Quay lại Enpass Companion để làm tiếp")
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    func openEnpass() {
        guard let enpass else { return }
        NSWorkspace.shared.openApplication(at: enpass, configuration: .init()) { [weak self] _, error in
            guard let error else { return }
            DispatchQueue.main.async { self?.problem = "Không mở được Enpass: \(error.localizedDescription)" }
        }
    }
}

struct WelcomeView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel
    @ObservedObject var welcome: WelcomeModel
    @ObservedObject var browsers: BrowserModel

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            Group {
                switch welcome.step {
                case .hello: hello
                case .create: create
                case .access: access
                case .unlock: LockView(model: app)
                case .extras: extras
                }
            }
            .frame(maxWidth: 560)
            Spacer(minLength: 24)
            footer
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func title(_ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 80, height: 80).accessibilityHidden(true)
            Text(title).font(.largeTitle.weight(.bold)).multilineTextAlignment(.center)
            Text(text).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hello: some View {
        VStack(spacing: 28) {
            title("Chào mừng đến Enpass Companion", "App dùng chung vault mật khẩu với Enpass trên máy Mac này.\nBạn đã dùng Enpass trên máy này chưa?")
            HStack(spacing: 12) {
                Button("Chưa, hướng dẫn tôi") { welcome.answer(usesEnpass: false) }.buttonStyle(.glass)
                Button("Đã dùng") { welcome.answer(usesEnpass: true) }.buttonStyle(.glassProminent)
            }
            .controlSize(.extraLarge)
        }
    }

    private var create: some View {
        VStack(spacing: 24) {
            if welcome.usesEnpass == true {
                title("Chưa thấy vault trên máy này", "Nếu trước giờ bạn chỉ dùng Enpass trên điện thoại, hãy cài Enpass cho Mac rồi khôi phục vault từ nơi đang đồng bộ.")
            } else {
                title("Tạo vault", "Vault là nơi cất mọi mật khẩu của bạn, mã hóa ngay trên máy.")
            }
            HStack(spacing: 12) {
                Button("Lấy vault từ WebDAV…") { main.makeVault(.webDAV) }.buttonStyle(.glass)
                if welcome.usesEnpass == false { Button("Tạo ngay trong app này…") { main.makeVault(.empty) }.buttonStyle(.glassProminent) }
            }
            .controlSize(.extraLarge)
            Text("Hoặc dùng chung vault với app Enpass trên máy này:").foregroundStyle(.secondary)
            card {
                StateRow(state: welcome.enpass == nil ? .needed : .done, title: "1. Cài Enpass",
                         text: welcome.enpass == nil ? "Tải từ Mac App Store." : "Đã có trên máy này.") {
                    if welcome.enpass == nil { Link("Mở App Store", destination: EnpassApp.store).buttonStyle(.glassProminent) }
                }
                Divider()
                StateRow(state: welcome.enpass == nil ? .optional : .needed,
                         title: welcome.usesEnpass == true ? "2. Mở Enpass và khôi phục vault" : "2. Mở Enpass và tạo vault",
                         text: welcome.usesEnpass == true ? "Làm theo các bước trong Enpass, dùng master password cũ của bạn."
                            : "Chọn dùng lần đầu, rồi đặt master password: một mật khẩu dài mà bạn nhớ được.") {
                    if welcome.enpass != nil { Button("Mở Enpass") { welcome.openEnpass() }.buttonStyle(.glassProminent) }
                }
            }
            if welcome.usesEnpass == false {
                Label("Quên master password là mất vault: không ai lấy lại được. Hãy ghi ra giấy và cất nơi an toàn.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Đang chờ vault. Có vault là app tự sang bước tiếp.").foregroundStyle(.secondary)
            }
            if !welcome.problem.isEmpty { Warning(text: welcome.problem) }
            Button("Vault của tôi nằm ở thư mục khác…") { main.chooseVault() }.buttonStyle(.link)
        }
    }

    private var access: some View {
        VStack(spacing: 24) {
            title("Đã thấy vault", "macOS cần bạn cho phép trước khi app dùng được. Bấm một lần, app dẫn qua từng quyền.")
            card {
                StateRow(state: .needed, title: "Đọc vault Enpass",
                         text: main.vaultStatus == .denied ? "macOS đang chặn. Bấm nút dưới đây để mở đúng trang cấp quyền."
                            : "macOS sẽ hỏi cho phép đọc dữ liệu của app khác. Chọn Allow.") {}
                Divider()
                StateRow(state: main.accessibility ? .done : .optional, title: "Accessibility",
                         text: "Để app gõ mật khẩu vào ô đang chọn ở app khác. Để sau cũng được.") {}
            }
            Button("Cấp quyền") { main.grantAll() }.buttonStyle(.glassProminent).controlSize(.extraLarge)
        }
    }

    private var extras: some View {
        VStack(spacing: 24) {
            title("Vault đã mở", main.count(.all) == 0 ? "Vault còn trống. Bạn thêm mục đầu tiên ngay trong app được." : "Có \(main.count(.all)) mục. Hai việc dưới đây giúp dùng tiện hơn, để sau cũng được.")
            card {
                StateRow(state: main.accessibility ? .done : .optional, title: "Điền vào app khác",
                         text: main.accessibility ? "Bấm \(app.shortcuts[.openPanel].label) ở bất kỳ đâu để tìm và điền." : "Cần quyền Accessibility.") {
                    if !main.accessibility { Button("Cấp quyền…") { main.grantAccessibility() } }
                }
                Divider()
                StateRow(state: browserReady ? .done : .optional, title: "Điền trong trình duyệt",
                         text: browserReady ? "Extension đang hoạt động."
                            : browsers.link.present.isEmpty ? "Extension chạy trên Chrome, Arc, Dia, Brave và Edge. Máy này chưa có trình duyệt nào trong số đó."
                            : "Cài extension trong \(browsers.link.present.map(\.name).joined(separator: ", ")), rồi gõ mã 6 số app hiện ra.") {
                    if !browserReady, !browsers.link.present.isEmpty { Button("Cài extension") { installExtension() } }
                }
            }
            Button("Bắt đầu dùng") { welcome.finish() }.buttonStyle(.glassProminent).controlSize(.extraLarge)
        }
    }

    private var browserReady: Bool {
        browsers.link.present.contains { [.working, .workingFromStore].contains(browsers.state($0)) }
    }

    /// In a browser that can take it: the default one may be Safari.
    private func installExtension() {
        let usual = NSWorkspace.shared.urlForApplication(toOpen: BrowserExtension.store)?.deletingPathExtension().lastPathComponent
        let present = browsers.link.present
        guard let browser = present.first(where: { usual.map($0.isPeer) ?? false }) ?? present.first,
              let target = NSWorkspace.shared.urlsForApplications(toOpen: BrowserExtension.store)
                .first(where: { browser.isPeer($0.deletingPathExtension().lastPathComponent) }) else {
            NSWorkspace.shared.open(BrowserExtension.store)
            return
        }
        NSWorkspace.shared.open([BrowserExtension.store], withApplicationAt: target, configuration: NSWorkspace.OpenConfiguration())
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 10) { content() }
            .padding(16)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
    }

    private var footer: some View {
        HStack {
            if welcome.usesEnpass != nil, [.create, .access].contains(welcome.step) { Button("Quay lại") { welcome.back() }.buttonStyle(.link) }
            Spacer()
            if welcome.step != .extras { Button("Bỏ qua hướng dẫn") { welcome.finish() }.buttonStyle(.link) }
        }
        .overlay {
            HStack(spacing: 7) {
                ForEach(WelcomeStep.allCases, id: \.rawValue) { step in
                    Circle().fill(step == welcome.step ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Bước \(welcome.step.rawValue + 1) trên \(WelcomeStep.allCases.count)")
        }
    }
}
