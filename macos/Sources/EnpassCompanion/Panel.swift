import AppKit
import Carbon.HIToolbox
import CompanionCore
import SwiftUI

/// Takes keyboard input without activating this app, so the app being filled stays in front.
private final class SearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class PanelController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let panel: SearchPanel
    private var monitor: Any?
    var openWindow: () -> Void = {}
    var edit: (_ uuid: String) -> Void = { _ in }

    init(model: AppModel) {
        self.model = model
        panel = SearchPanel(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.isMovableByWindowBackground = true
        let glass = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        glass.cornerRadius = 28
        let content = NSHostingView(rootView: PanelView(model: model, openWindow: { [weak self] in
            self?.close()
            self?.openWindow()
        }))
        content.safeAreaRegions = []
        glass.contentView = content
        panel.contentView = glass
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            return self.handle(event)
        }
    }

    func toggle() {
        if panel.isVisible {
            close()
            return
        }
        let front = FrontApp.capture()
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        model.prepare(context: front.context, pid: front.pid)
        model.panelVisible = true
    }

    func close() {
        panel.orderOut(nil)
        model.panelVisible = false
    }

    /// The system authentication prompt leaves the panel without the keyboard.
    func refocus() {
        if panel.isVisible { panel.makeKeyAndOrderFront(nil) }
    }

    func windowDidResignKey(_ notification: Notification) {
        // the system authentication prompt takes key focus while unlocking
        if !model.busy { close() }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        // let an input method finish composing (Vietnamese typing) before acting on keys
        if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return event }

        let combo = KeyCombo(event)
        if model.unlocked, let action = model.shortcuts.panelAction(for: combo) {
            perform(action)
            return nil
        }
        let command = event.modifierFlags.contains(.command)
        switch Int(event.keyCode) {
        case kVK_Escape:
            close()
        case kVK_Return where !model.unlocked, kVK_ANSI_KeypadEnter where !model.unlocked:
            model.unlockWithPassword()
        case kVK_DownArrow:
            model.move(1)
        case kVK_UpArrow:
            model.move(-1)
        // this panel gets no menu keys, so the usual editing ones are handled here
        case kVK_ANSI_C where combo.modifiers == KeyCombo.command:
            NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        case kVK_ANSI_V where command:
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        case kVK_ANSI_A where command:
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        default:
            return event
        }
        return nil
    }

    private func perform(_ action: ShortcutAction) {
        switch action {
        case .openPanel: break // the global hot key
        case .fillPassword: model.fill(.password)
        case .fillBoth: model.fill(.loginAndPassword)
        case .fillLogin: model.fill(.login)
        case .fillCode: model.fill(.code)
        case .copyPassword: model.copyPassword()
        case .copyCode: model.copyCode()
        case .edit:
            if let uuid = model.selected?.uuid {
                close()
                edit(uuid)
            }
        }
    }
}
