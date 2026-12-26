import AppKit
import SwiftUI

/// A short confirmation near the bottom of the screen. It outlives the quick panel, which closes
/// on copying, and never takes the keyboard or the mouse. Never pass it a secret.
enum Toast {
    private static var panel: NSPanel?
    private static var hiding: DispatchWorkItem?

    static func show(_ title: String, detail: String = "", failed: Bool = false) {
        hiding?.cancel()
        panel?.orderOut(nil)

        let content = NSHostingView(rootView: ToastView(title: title, detail: detail, failed: failed))
        let size = content.fittingSize
        let shown = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        shown.isOpaque = false
        shown.backgroundColor = .clear
        shown.hasShadow = true
        shown.level = .statusBar
        shown.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        shown.isReleasedWhenClosed = false
        shown.hidesOnDeactivate = false
        shown.ignoresMouseEvents = true
        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
        glass.cornerRadius = size.height / 2
        glass.contentView = content
        shown.contentView = glass

        let mouse = NSEvent.mouseLocation
        if let area = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame {
            shown.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.minY + 90))
        }
        shown.alphaValue = 0
        shown.orderFrontRegardless()
        fade(shown, to: 1, 0.12)
        panel = shown

        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: detail.isEmpty ? title : "\(title), \(detail)",
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])

        let hide = DispatchWorkItem {
            fade(shown, to: 0, 0.25) {
                shown.orderOut(nil)
                if panel === shown { panel = nil }
            }
        }
        hiding = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + (failed ? 3 : 1.8), execute: hide)
    }

    private static func fade(_ target: NSPanel, to alpha: CGFloat, _ seconds: TimeInterval, then: @escaping () -> Void = {}) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = seconds
            target.animator().alphaValue = alpha
        }, completionHandler: then)
    }
}

private struct ToastView: View {
    let title: String
    let detail: String
    let failed: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(failed ? Color.orange : Color.green)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.semibold))
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(maxWidth: 420)
        .fixedSize()
    }
}
