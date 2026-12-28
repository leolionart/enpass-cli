import AppKit
import CompanionCore
import SwiftUI

/// The code to type in the browser. It stays above other windows and leaves the keyboard with the browser.
enum PairingPanel {
    private static var panel: NSPanel?
    private static var expiry: DispatchWorkItem?

    static func show(_ code: String, browser: String, cancel: @escaping () -> Void) {
        close()
        let content = NSHostingView(rootView: PairingView(code: code, browser: browser) {
            cancel()
            close()
        })
        let shown = NSPanel(contentRect: NSRect(origin: .zero, size: content.fittingSize), styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView],
                            backing: .buffered, defer: false)
        shown.titleVisibility = .hidden
        shown.titlebarAppearsTransparent = true
        shown.isMovableByWindowBackground = true
        shown.level = .statusBar
        shown.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        shown.isReleasedWhenClosed = false
        shown.hidesOnDeactivate = false
        shown.becomesKeyOnlyIfNeeded = true
        shown.contentView = content
        let mouse = NSEvent.mouseLocation
        if let area = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame {
            // a corner, so that it does not cover the page asking for the code
            shown.setFrameTopLeftPoint(NSPoint(x: area.maxX - shown.frame.width - 20, y: area.maxY - 20))
        }
        shown.orderFrontRegardless()
        panel = shown
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: "Mã kết nối \(browser): \(code.map(String.init).joined(separator: " "))",
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
        let expire = DispatchWorkItem { close() }
        expiry = expire
        DispatchQueue.main.asyncAfter(deadline: .now() + BrowserService.pairingLifetime, execute: expire)
    }

    static func close() {
        expiry?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct PairingView: View {
    let code: String
    let browser: String
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Kết nối \(browser)?").font(.headline)
            Text(code.prefix(3) + " " + code.suffix(3))
                .font(.system(size: 34, weight: .semibold, design: .monospaced))
                .frame(maxWidth: .infinity)
            Text("Gõ mã này vào trang kết nối trong \(browser). Trình duyệt đó sẽ lấy được tài khoản, mật khẩu và mã OTP của trang đang mở khi vault mở, tìm được tên và tài khoản của mọi mục, và lưu tài khoản khi bạn bấm Lưu.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Không phải bạn yêu cầu thì bấm Hủy.").font(.callout)
                Spacer()
                Button("Hủy", action: cancel)
            }
        }
        .padding(18)
        .frame(width: 340)
    }
}
