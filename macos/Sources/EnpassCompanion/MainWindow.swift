import AppKit
import SwiftUI

/// The vault window and the settings window. The app joins the Dock only while one is open.
final class MainWindowController: NSObject, NSWindowDelegate {
    private let model: MainModel
    private var window: NSWindow?
    private var settings: NSWindow?
    private var tabs: NSTabViewController?

    init(model: MainModel) {
        self.model = model
    }

    var isKey: Bool { window?.isKeyWindow == true }

    func show() {
        if window == nil {
            let content = NSHostingController(rootView: MainView(app: model.app, main: model))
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
            let controller = NSTabViewController()
            controller.tabStyle = .toolbar
            func add<Content: View>(_ title: String, _ symbol: String, _ view: Content) {
                let page = NSHostingController(rootView: view.frame(width: 640, height: 560))
                page.title = title
                // the tab controller sizes its window from this, not from the SwiftUI frame
                page.sizingOptions = []
                page.preferredContentSize = NSSize(width: 640, height: 560)
                let item = NSTabViewItem(viewController: page)
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
                controller.addTabViewItem(item)
            }
            add("Chung", "gearshape", SettingsPage(app: model.app, main: model))
            add("Phím tắt", "keyboard", ShortcutsPage(app: model.app, main: model))
            add("Trình duyệt", "globe", BrowserPage(browsers: model.browsers, autoFill: model.autoFill))
            add("Đồng bộ", "arrow.triangle.2.circlepath", SyncPage(sync: model.sync, app: model.app))
            add("Quyền truy cập", "checkmark.shield", SetupPage(app: model.app, main: model))
            add("Agent", "terminal", AgentPage(main: model))
            let created = NSWindow(contentViewController: controller)
            created.styleMask = [.titled, .closable]
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            settings = created
            tabs = controller
        }
        tabs?.selectedTabViewItemIndex = tab.rawValue
        present(settings)
    }

    private func present(_ target: NSWindow?) {
        NSApp.setActivationPolicy(.regular)
        target?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.appear(watching: settings?.isVisible == true)
    }

    func windowDidBecomeKey(_ notification: Notification) {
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
