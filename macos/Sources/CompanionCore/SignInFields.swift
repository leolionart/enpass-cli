import ApplicationServices
import Foundation

/// A field of a web page, as Accessibility describes it.
public struct PageField: Equatable {
    public var secure: Bool
    public var focused: Bool
    /// Its label, placeholder and id.
    public var hint: String

    public init(secure: Bool = false, focused: Bool = false, hint: String = "") {
        self.secure = secure
        self.focused = focused
        self.hint = hint
    }

    private func says(_ pattern: String) -> Bool {
        hint.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    var isOther: Bool { says("search|captcha|coupon|tìm|one.?time|\\botp\\b|\\b2fa\\b|verification|mã xác") }
    var isAccount: Bool { says("user|e-?mail|log.?in|account|identifier|phone|tài khoản|đăng nhập|điện thoại") }
    /// Shown as plain text with the page's eye button.
    var isShownPassword: Bool { !secure && says("passw|mật khẩu") }

    /// Which of the fields, in the order of the page, take the account and the password.
    public static func choose(_ fields: [PageField]) -> (login: Int?, password: Int?) {
        let focused = fields.firstIndex { $0.focused && !$0.isOther }
        func isPassword(_ index: Int) -> Bool { (fields[index].secure || fields[index].isShownPassword) && !fields[index].isOther }
        let passwords = fields.indices.filter(isPassword)
        let password = focused.flatMap { at in passwords.first { $0 >= at } } ?? passwords.first
        // the field the user is in needs no proof; any other could be the search of the site
        if let focused, !isPassword(focused), focused < password ?? .max { return (focused, password) }
        return (fields.indices.last { $0 < password ?? .max && !isPassword($0) && fields[$0].isAccount && !fields[$0].isOther }, password)
    }
}

/// Finds the sign-in fields of the web page in front, so that a password goes in the password field wherever the caret is.
public enum SignInFields {
    public enum Page {
        /// Not a web page, or one that the app does not show to others.
        case unreadable
        case fields(login: AXUIElement?, password: AXUIElement?, focusInPage: Bool)
    }

    /// Chrome and its relatives describe pages only once asked, and start about two seconds later.
    public static func wake(_ pid: pid_t) {
        // they do it although they answer with an error
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    public static func read(_ pid: pid_t) -> Page {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.5)
        let focused = focusedElement(pid)
        let around = focused.flatMap(webArea)
        guard let area = around ?? element(application, kAXFocusedWindowAttribute).flatMap(findPage) else { return .unreadable }
        let found = textFields(in: area).filter { field in
            // a page inside this one may belong to someone else
            guard let own = webArea(of: field), CFEqual(own, area) else { return false }
            return canType(field)
        }
        let described = found.map { field in
            PageField(secure: text(field, kAXSubroleAttribute) == kAXSecureTextFieldSubrole as String,
                      focused: focused.map { CFEqual($0, field) } ?? false,
                      hint: (text(field, kAXSubroleAttribute) == kAXSearchFieldSubrole as String ? "search " : "")
                          + [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, "AXDOMIdentifier"]
                          .compactMap { text(field, $0) }.joined(separator: " "))
        }
        let chosen = PageField.choose(described)
        return .fields(login: chosen.login.map { found[$0] }, password: chosen.password.map { found[$0] }, focusInPage: around != nil)
    }

    /// Moves the keyboard to the field, with what it holds selected so that typing replaces it. False when the page did not let it.
    public static func focus(_ field: AXUIElement, in pid: pid_t) -> Bool {
        let deadline = Date().addingTimeInterval(1)
        while !hasFocus(field, in: pid) {
            guard Date() < deadline else { return false }
            AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            usleep(50_000)
        }
        if let length = text(field, kAXValueAttribute)?.utf16.count, length > 0 {
            var range = CFRange(location: 0, length: length)
            if let all = AXValueCreate(.cfRange, &range) {
                AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, all)
            }
        }
        usleep(80_000)
        return hasFocus(field, in: pid)
    }

    /// Until the page shows what was typed, or a moment when it writes it in a way of its own.
    public static func waitFor(_ typed: String, in field: AXUIElement) {
        let deadline = Date().addingTimeInterval(1)
        while text(field, kAXValueAttribute) != typed, Date() < deadline { usleep(20_000) }
    }

    public static func hasFocus(_ field: AXUIElement, in pid: pid_t) -> Bool {
        focusedElement(pid).map { CFEqual($0, field) } ?? false
    }

    private static func focusedElement(_ pid: pid_t) -> AXUIElement? {
        element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute)
    }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let found = value(element, name), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        return (found as! AXUIElement)
    }

    private static func text(_ element: AXUIElement, _ name: String) -> String? { value(element, name) as? String }

    private static func isPage(_ element: AXUIElement) -> Bool {
        // the browser's own bars can be web pages too
        text(element, kAXRoleAttribute) == "AXWebArea" && ["http", "https", "file"].contains((value(element, "AXURL") as? URL)?.scheme ?? "")
    }

    private static func webArea(of start: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = start
        for _ in 0..<200 {
            guard let here = current else { return nil }
            if text(here, kAXRoleAttribute) == "AXWebArea" { return isPage(here) ? here : nil }
            current = element(here, kAXParentAttribute)
        }
        return nil
    }

    private static func findPage(in window: AXUIElement) -> AXUIElement? {
        walk(window, seconds: 0.5) { isPage($0) }.first
    }

    private static func textFields(in area: AXUIElement) -> [AXUIElement] {
        let query: [String: Any] = ["AXSearchKey": "AXTextFieldSearchKey", "AXDirection": "AXDirectionNext",
                                    "AXResultsLimit": 60, "AXImmediateDescendantsOnly": false]
        var answer: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(area, "AXUIElementsForSearchPredicate" as CFString, query as CFDictionary, &answer) == .success,
           let found = answer as? [AXUIElement], !found.isEmpty {
            return found.filter(isTextField)
        }
        return walk(area, seconds: 1, all: true, isTextField)
    }

    private static func isTextField(_ element: AXUIElement) -> Bool {
        [kAXTextFieldRole, kAXComboBoxRole].contains(text(element, kAXRoleAttribute))
    }

    private static func canType(_ field: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue,
              let given = value(field, kAXSizeAttribute), CFGetTypeID(given) == AXValueGetTypeID() else { return false }
        var size = CGSize.zero
        return AXValueGetValue(given as! AXValue, .cgSize, &size) && size.width > 1 && size.height > 1
    }

    /// In the order of the page.
    private static func walk(_ root: AXUIElement, seconds: TimeInterval, all: Bool = false, _ matches: (AXUIElement) -> Bool) -> [AXUIElement] {
        let deadline = Date().addingTimeInterval(seconds)
        var stack = [root], found: [AXUIElement] = []
        while let next = stack.popLast(), Date() < deadline {
            if matches(next) {
                found.append(next)
                if !all { break }
                continue
            }
            stack += ((value(next, kAXChildrenAttribute) as? [AXUIElement]) ?? []).reversed()
        }
        return found
    }
}
