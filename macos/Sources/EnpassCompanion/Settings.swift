import Carbon.HIToolbox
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

    static var hotKeyCode: Int {
        get { store.object(forKey: "hotKeyCode") as? Int ?? kVK_ANSI_Backslash }
        set { store.set(newValue, forKey: "hotKeyCode") }
    }

    static var hotKeyModifiers: Int {
        get { store.object(forKey: "hotKeyModifiers") as? Int ?? (cmdKey | optionKey) }
        set { store.set(newValue, forKey: "hotKeyModifiers") }
    }

    static var hotKeyLabel: String {
        get { store.string(forKey: "hotKeyLabel") ?? "⌥⌘\\" }
        set { store.set(newValue, forKey: "hotKeyLabel") }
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

    /// Ask a website for its icon when this Mac has none.
    static var downloadIcons: Bool {
        get { store.object(forKey: "downloadIcons") as? Bool ?? true }
        set { store.set(newValue, forKey: "downloadIcons") }
    }
}
