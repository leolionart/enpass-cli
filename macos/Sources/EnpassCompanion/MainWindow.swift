import AppKit
import SwiftUI

/// The vault window and the settings window. The app joins the Dock only while one is open.
final class MainWindowController: NSObject, NSWindowDelegate {
    private let model: MainModel
    private var window: NSWindow?
    private var settings: NSWindow?

    init(model: MainModel) {
        self.model = model
    }

    var isKey: Bool { window?.isKeyWindow == true }

    /// Puts the cursor in the search field. False when the vault window is not in front or has none, as while locked.
    func focusSearch() -> Bool {
        guard let window, window.isKeyWindow else { return false }
        return Self.focusSearch(in: window)
    }

    static func focusSearch(in window: NSWindow) -> Bool {
        if let item = window.toolbar?.items.lazy.compactMap({ $0 as? NSSearchToolbarItem }).first {
            item.beginSearchInteraction()
            item.searchField.selectText(nil)
            return true
        }
        guard let field = searchField(in: window.contentView?.superview) else { return false }
        field.selectText(nil)
        return true
    }

    private static func searchField(in view: NSView?) -> NSSearchField? {
        guard let view else { return nil }
        if let field = view as? NSSearchField, !field.isHiddenOrHasHiddenAncestor { return field }
        return view.subviews.lazy.compactMap(searchField).first
    }

    func show() {
        if window == nil {
            let content = NSHostingController(rootView: MainView(app: model.app, main: model, welcome: model.welcome))
            // lets the SwiftUI toolbar, title and search field live in the window's own bar
            content.sceneBridgingOptions = [.toolbars, .title]
            let created = NSWindow(contentViewController: content)
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            created.toolbarStyle = .unified
            created.title = "Enpass Companion"
            created.setContentSize(NSSize(width: 1080, height: 700))
            created.contentMinSize = NSSize(width: 920, height: 580)
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            created.setFrameAutosaveName("main")
            window = created
        }
        present(window)
    }

    func showSettings(_ tab: SettingsTab) {
        if settings == nil {
            let content = NSHostingController(rootView: SettingsView(app: model.app, main: model, sync: model.sync, browsers: model.browsers))
            content.sceneBridgingOptions = [.toolbars, .title]
            content.sizingOptions = []
            let created = NSWindow(contentViewController: content)
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            created.toolbarStyle = .unified
            created.setContentSize(NSSize(width: 860, height: 640))
            created.contentMinSize = NSSize(width: 760, height: 480)
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            created.setFrameAutosaveName("settings")
            settings = created
        }
        model.settingsTab = tab
        present(settings)
    }

    private func present(_ target: NSWindow?) {
        NSApp.setActivationPolicy(.regular)
        target?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.appear(watching: settings?.isVisible == true)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.welcome.look()
        // without the settings window nothing polls, so look again when the user comes back
        if settings?.isVisible != true { model.refresh() }
    }

    func windowDidResignKey(_ notification: Notification) {
        // recording takes every key press, so it must not go on out of sight
        if notification.object as? NSWindow === settings { model.stopRecording() }
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        let other = closing === window ? settings : window
        if other?.isVisible == true {
            if closing === settings { model.settingsClosed() } else { model.vaultClosed() }
            return
        }
        model.disappear()
        NSApp.setActivationPolicy(.accessory)
    }
}
