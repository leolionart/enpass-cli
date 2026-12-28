import Foundation

/// A key with its modifiers. Modifiers use the Carbon values, which global hot keys need.
public struct KeyCombo: Codable, Equatable {
    public static let command = 256, shift = 512, option = 2048, control = 4096
    static let returnKey = 36

    public let keyCode: Int
    public let modifiers: Int
    /// What the key is called on the keyboard layout it was recorded with.
    public let key: String

    public init(keyCode: Int, modifiers: Int, key: String) {
        self.keyCode = keyCode == 76 ? Self.returnKey : keyCode // the keypad's Enter
        self.modifiers = modifiers & (Self.command | Self.shift | Self.option | Self.control)
        self.key = Self.named[self.keyCode]?.label ?? key.uppercased()
    }

    /// The same keys, whatever they are called.
    public static func == (a: KeyCombo, b: KeyCombo) -> Bool { a.keyCode == b.keyCode && a.modifiers == b.modifiers }

    public var label: String {
        [(Self.control, "⌃"), (Self.option, "⌥"), (Self.shift, "⇧"), (Self.command, "⌘")]
            .filter { modifiers & $0.0 != 0 }.map(\.1).joined() + key
    }

    /// The character a menu item needs for this key.
    public var menuKey: String { Self.named[keyCode]?.character ?? key.lowercased() }

    public var isFunctionKey: Bool { Self.functionKeys.contains(keyCode) }

    func has(_ modifier: Int) -> Bool { modifiers & modifier != 0 }

    private static let functionKeys = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]

    /// Keys that type nothing readable.
    private static let named: [Int: (label: String, character: String)] = {
        var keys: [Int: (label: String, character: String)] = [
            36: ("↩", "\r"), 48: ("⇥", "\t"), 49: ("Space", " "), 51: ("⌫", "\u{8}"), 117: ("⌦", "\u{F728}"),
            126: ("↑", "\u{F700}"), 125: ("↓", "\u{F701}"), 123: ("←", "\u{F702}"), 124: ("→", "\u{F703}"),
            115: ("↖", "\u{F729}"), 119: ("↘", "\u{F72B}"), 116: ("⇞", "\u{F72C}"), 121: ("⇟", "\u{F72D}"),
        ]
        for (index, code) in functionKeys.enumerated() {
            keys[code] = ("F\(index + 1)", String(UnicodeScalar(UInt32(0xF704 + index))!))
        }
        return keys
    }()
}

public enum ShortcutAction: String, CaseIterable {
    case openPanel, fillPassword, fillBoth, fillLogin, fillCode, copyPassword, copyCode, edit

    public var name: String {
        switch self {
        case .openPanel: return "Mở hoặc đóng panel"
        case .fillPassword: return "Điền mật khẩu"
        case .fillBoth: return "Điền tài khoản và mật khẩu"
        case .fillLogin: return "Điền tài khoản"
        case .fillCode: return "Điền mã OTP"
        case .copyPassword: return "Sao chép mật khẩu"
        case .copyCode: return "Sao chép mã OTP"
        case .edit: return "Sửa mục đang chọn"
        }
    }

    public var standard: KeyCombo {
        let command = KeyCombo.command
        switch self {
        case .openPanel: return KeyCombo(keyCode: 42, modifiers: command | KeyCombo.option, key: "\\")
        case .fillPassword: return KeyCombo(keyCode: KeyCombo.returnKey, modifiers: 0, key: "")
        case .fillBoth: return KeyCombo(keyCode: KeyCombo.returnKey, modifiers: command, key: "")
        case .fillLogin: return KeyCombo(keyCode: KeyCombo.returnKey, modifiers: KeyCombo.option, key: "")
        case .fillCode: return KeyCombo(keyCode: 17, modifiers: command, key: "T")
        case .copyPassword: return KeyCombo(keyCode: 8, modifiers: command, key: "C")
        case .copyCode: return KeyCombo(keyCode: 8, modifiers: command | KeyCombo.shift, key: "C")
        case .edit: return KeyCombo(keyCode: 14, modifiers: command, key: "E")
        }
    }

    /// Only works in the panel, where Return has no other meaning.
    var fills: Bool { [.fillPassword, .fillBoth, .fillLogin, .fillCode].contains(self) }
}

/// Which keys do what. Only the changed ones are kept, by action name.
public struct Shortcuts: Equatable {
    public private(set) var changed: [String: KeyCombo]

    public init(changed: [String: KeyCombo] = [:]) { self.changed = changed }

    public subscript(action: ShortcutAction) -> KeyCombo {
        get { changed[action.rawValue] ?? action.standard }
        set { changed[action.rawValue] = newValue == action.standard ? nil : newValue }
    }

    public func isChanged(_ action: ShortcutAction) -> Bool { changed[action.rawValue] != nil }

    /// What a key press in the panel means.
    public func panelAction(for combo: KeyCombo) -> ShortcutAction? {
        let actions = ShortcutAction.allCases.filter { $0 != .openPanel }
        if let exact = actions.first(where: { self[$0] == combo }) { return exact }
        // Control works for copying too, the habit from other systems
        guard combo.has(KeyCombo.control), !combo.has(KeyCombo.command) else { return nil }
        let swapped = KeyCombo(keyCode: combo.keyCode, modifiers: combo.modifiers ^ KeyCombo.control | KeyCombo.command, key: combo.key)
        return [.copyPassword, .copyCode].first { self[$0] == swapped }
    }

    /// Why these keys cannot be used for the action, nil when they can.
    public func problem(with combo: KeyCombo, for action: ShortcutAction) -> String? {
        if combo.modifiers == KeyCombo.command {
            let fixed = ["X", "V", "A", "Z", "Q", "W", "H", "M", "S", "F", "K", ","]
            if fixed.contains(combo.key) || (combo.key == "C" && action != .copyPassword) {
                return "\(combo.label) là phím chuẩn của macOS hoặc của app, hãy chọn tổ hợp khác."
            }
        }
        let strong = combo.has(KeyCombo.command) || combo.has(KeyCombo.control) || combo.isFunctionKey
        if action == .openPanel {
            if !strong && !combo.has(KeyCombo.option) { return "Phím tắt cần có ⌘, ⌥ hoặc ⌃." }
        } else if !strong && !(action.fills && combo.keyCode == KeyCombo.returnKey) {
            // anything else would get in the way of typing
            return action.fills ? "Phím tắt cần có ⌘ hoặc ⌃, trừ phím ↩." : "Phím tắt cần có ⌘ hoặc ⌃."
        }
        if let other = ShortcutAction.allCases.first(where: { $0 != action && self[$0] == combo }) {
            return "\(combo.label) đang dùng cho “\(other.name)”."
        }
        return nil
    }
}
