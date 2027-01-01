import CompanionCore
import Foundation

enum Settings {
    private static let store = UserDefaults.standard

    static var vaultPath: String? {
        get { store.string(forKey: "vaultPath") }
        set { store.set(newValue, forKey: "vaultPath") }
    }

    /// Set once the vault has been read, so later launches can check it without surprising anyone.
    static var vaultVerified: Bool {
        get { store.bool(forKey: "vaultVerified") }
        set { store.set(newValue, forKey: "vaultVerified") }
    }

    /// The first-run screens are over. Those who used the app before there were any never see them.
    static var welcomed: Bool {
        get { store.object(forKey: "welcomed") as? Bool ?? vaultVerified }
        set { store.set(newValue, forKey: "welcomed") }
    }

    /// Going through the permissions one by one, which a restart of the app must not end.
    static var isGranting: Bool {
        get { store.bool(forKey: "isGranting") }
        set { store.set(newValue, forKey: "isGranting") }
    }

    static var shortcuts: Shortcuts {
        get {
            let saved = store.data(forKey: "shortcuts").flatMap { try? JSONDecoder().decode([String: KeyCombo].self, from: $0) }
            var shortcuts = Shortcuts(changed: saved ?? [:])
            // the global shortcut has had its own keys since the first version
            if let code = store.object(forKey: "hotKeyCode") as? Int, let modifiers = store.object(forKey: "hotKeyModifiers") as? Int {
                let label = store.string(forKey: "hotKeyLabel") ?? "?"
                shortcuts[.openPanel] = KeyCombo(keyCode: code, modifiers: modifiers, key: String(label.drop { "⌃⌥⇧⌘".contains($0) }))
            }
            return shortcuts
        }
        set {
            let global = newValue[.openPanel]
            store.set(global.keyCode, forKey: "hotKeyCode")
            store.set(global.modifiers, forKey: "hotKeyModifiers")
            store.set(global.label, forKey: "hotKeyLabel")
            let others = newValue.changed.filter { $0.key != ShortcutAction.openPanel.rawValue }
            store.set(try? JSONEncoder().encode(others), forKey: "shortcuts")
        }
    }

    static var autoLockMinutes: Int {
        get { store.object(forKey: "autoLockMinutes") as? Int ?? 10 }
        set { store.set(newValue, forKey: "autoLockMinutes") }
    }

    /// Never lock by itself: no idle timer, and sleep or a locked screen leave the vault open.
    static var keepUnlocked: Bool {
        get { store.bool(forKey: "keepUnlocked") }
        set { store.set(newValue, forKey: "keepUnlocked") }
    }

    /// No agent gets anything. Switching this off by hand only brings the questions back; what is let in without one is sealed.
    static var agentsBlocked: Bool {
        get { store.bool(forKey: "agentsBlocked") }
        set { store.set(newValue, forKey: "agentsBlocked") }
    }

    /// An agent that needs the locked vault makes the app ask for it to be opened.
    static var remindForAgents: Bool {
        get { store.object(forKey: "remindForAgents") as? Bool ?? true }
        set { store.set(newValue, forKey: "remindForAgents") }
    }

    static var itemSort: ItemSort {
        get { store.string(forKey: "itemSort").flatMap(ItemSort.init(rawValue:)) ?? .name }
        set { store.set(newValue.rawValue, forKey: "itemSort") }
    }

    static var sortReversed: Bool {
        get { store.bool(forKey: "sortReversed") }
        set { store.set(newValue, forKey: "sortReversed") }
    }

    static var clipboardSeconds: Int {
        get { store.object(forKey: "clipboardSeconds") as? Int ?? 30 }
        set { store.set(newValue, forKey: "clipboardSeconds") }
    }

    /// Type the password, then leave the one-time code on the clipboard.
    static var copyCodeAfterFill: Bool {
        get { store.object(forKey: "copyCodeAfterFill") as? Bool ?? true }
        set { store.set(newValue, forKey: "copyCodeAfterFill") }
    }

    static var generatorLength: Int {
        get { store.object(forKey: "generatorLength") as? Int ?? 20 }
        set { store.set(newValue, forKey: "generatorLength") }
    }

    static var generatorSymbols: Bool {
        get { store.object(forKey: "generatorSymbols") as? Bool ?? true }
        set { store.set(newValue, forKey: "generatorSymbols") }
    }

    /// The user has read what writing to a synced vault can mean.
    static var writeAcknowledged: Bool {
        get { store.bool(forKey: "writeAcknowledged") }
        set { store.set(newValue, forKey: "writeAcknowledged") }
    }

    /// The vault.enpassdbsync this vault is merged with, and the vault it was chosen for.
    static var syncFile: String? {
        get { store.string(forKey: "syncFile") }
        set { store.set(newValue, forKey: "syncFile") }
    }

    /// The WebDAV copy, in place of a file. Its password is encrypted to the vault.
    static var syncRemote: SyncRemote? {
        get { store.data(forKey: "syncRemote").flatMap { try? JSONDecoder().decode(SyncRemote.self, from: $0) } }
        set { store.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "syncRemote") }
    }

    static var syncVault: String? {
        get { store.string(forKey: "syncVault") }
        set { store.set(newValue, forKey: "syncVault") }
    }

    /// Set by the first sync the user agreed to.
    static var syncAutomatically: Bool {
        get { store.bool(forKey: "syncAutomatically") }
        set { store.set(newValue, forKey: "syncAutomatically") }
    }

    /// Browsers whose extension has reached the app, with its version.
    static var browserVersions: [String: String] {
        get { store.dictionary(forKey: "browserVersions") as? [String: String] ?? [:] }
        set { store.set(newValue, forKey: "browserVersions") }
    }

    /// Browsers whose extension came from the Chrome Web Store.
    static var storeBrowsers: Set<String> {
        get { Set(store.stringArray(forKey: "storeBrowsers") ?? []) }
        set { store.set(newValue.sorted(), forKey: "storeBrowsers") }
    }

    /// Browsers the user disconnected, which the app then does not connect by itself.
    static var declinedBrowsers: Set<String> {
        get { Set(store.stringArray(forKey: "declinedBrowsers") ?? []) }
        set { store.set(newValue.sorted(), forKey: "declinedBrowsers") }
    }

    /// Ask a website for its icon when this Mac has none.
    static var downloadIcons: Bool {
        get { store.object(forKey: "downloadIcons") as? Bool ?? true }
        set { store.set(newValue, forKey: "downloadIcons") }
    }
}
