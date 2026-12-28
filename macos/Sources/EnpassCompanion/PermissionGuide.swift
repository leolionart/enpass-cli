import AppKit
import SwiftUI

/// The permissions only the user can give, in System Settings.
enum Permission {
    case fullDisk, accessibility

    fileprivate var pane: String { self == .fullDisk ? "Privacy_AllFiles" : "Privacy_Accessibility" }
    fileprivate var title: String { self == .fullDisk ? "Cho app đọc vault" : "Cho app điền vào ô nhập" }
    fileprivate var text: String {
        switch self {
        case .fullDisk: return "Kéo icon này vào danh sách Full Disk Access, hoặc bật công tắc EnpassCompanion nếu đã có. Quyền này cho app đọc mọi file của bạn."
        case .accessibility: return "Bật công tắc EnpassCompanion trong danh sách. Chưa thấy app thì kéo icon này vào."
        }
    }
}

/// Opens the right page of System Settings and floats above it with what to do there, until the permission is given.
enum PermissionGuide {
    private static var panel: NSPanel?
    private static var poll: Timer?

    /// `granted` is asked again and again; `done` hears true once it is, false when the user closed the guide.
    static func show(_ permission: Permission, granted: @escaping () -> Bool, done: @escaping (Bool) -> Void) {
        close()
        // this also puts the app in the list, switched off
        if permission == .accessibility { Typer.requestTrust() }
        openPane(permission)

        let content = NSHostingView(rootView: GuideView(permission: permission, open: { openPane(permission) }, cancel: {
            close()
            done(false)
        }))
        let shown = NSPanel(contentRect: NSRect(origin: .zero, size: content.fittingSize), styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView],
                            backing: .buffered, defer: false)
        shown.titleVisibility = .hidden
        shown.titlebarAppearsTransparent = true
        shown.level = .floating
        shown.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        shown.isReleasedWhenClosed = false
        shown.hidesOnDeactivate = false
        shown.becomesKeyOnlyIfNeeded = true
        shown.contentView = content
        if let area = NSScreen.main?.visibleFrame {
            shown.setFrameOrigin(NSPoint(x: area.midX - shown.frame.width / 2, y: area.minY + 24))
        }
        shown.orderFrontRegardless()
        panel = shown
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            guard granted() else { return }
            close()
            done(true)
        }
    }

    static func close() {
        poll?.invalidate()
        poll = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private static func openPane(_ permission: Permission) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + permission.pane) { NSWorkspace.shared.open(url) }
    }

    /// Full Disk Access often counts only from the next start.
    static func relaunch() {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"", "sh",
                            String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do {
            try waiter.run()
            NSApp.terminate(nil)
        } catch {
            NSSound.beep()
        }
    }
}

private struct GuideView: View {
    let permission: Permission
    let open: () -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            VStack(spacing: 4) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable().frame(width: 64, height: 64)
                Text("Kéo icon").font(.caption).foregroundStyle(.secondary)
            }
            .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
            .accessibilityLabel("EnpassCompanion, kéo vào danh sách trong System Settings")
            VStack(alignment: .leading, spacing: 8) {
                Text(permission.title).font(.headline)
                Text(permission.text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Mở lại System Settings", action: open)
                    if permission == .fullDisk { Button("Đã bật, mở lại app") { PermissionGuide.relaunch() } }
                    Spacer()
                    Button("Để sau", action: cancel)
                }
                .controlSize(.small)
            }
        }
        .padding(18)
        .frame(width: 480)
    }
}
