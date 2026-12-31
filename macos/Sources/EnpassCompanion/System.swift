import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CompanionCore

extension KeyCombo {
    init(_ event: NSEvent) {
        var modifiers = 0
        for (flag, value) in [(NSEvent.ModifierFlags.control, KeyCombo.control), (.option, KeyCombo.option),
                              (.shift, KeyCombo.shift), (.command, KeyCombo.command)] where event.modifierFlags.contains(flag) {
            modifiers |= value
        }
        // as with ⌘ held: some layouts type other characters without it
        self.init(keyCode: Int(event.keyCode), modifiers: modifiers, key: event.characters(byApplyingModifiers: .command) ?? "")
    }

    var menuModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & KeyCombo.control != 0 { flags.insert(.control) }
        if modifiers & KeyCombo.option != 0 { flags.insert(.option) }
        if modifiers & KeyCombo.shift != 0 { flags.insert(.shift) }
        if modifiers & KeyCombo.command != 0 { flags.insert(.command) }
        return flags
    }
}

/// A system-wide shortcut. Carbon hot keys need no privacy permission.
final class HotKey {
    static let shared = HotKey()
    var action: () -> Void = {}
    private(set) var isRegistered = false
    private var reference: EventHotKeyRef?
    private var installed = false

    @discardableResult
    func register(_ combo: KeyCombo) -> Bool {
        unregister()
        if !installed {
            var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                HotKey.shared.action()
                return noErr
            }, 1, &event, nil, nil)
            installed = true
        }
        let id = EventHotKeyID(signature: OSType(0x454E5043), id: 1)
        isRegistered = RegisterEventHotKey(UInt32(combo.keyCode), UInt32(combo.modifiers), id, GetApplicationEventTarget(), 0, &reference) == noErr
        return isRegistered
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
        isRegistered = false
    }
}

/// Types text into the focused field with synthetic keyboard events (needs Accessibility).
enum Typer {
    enum Step {
        case text(String)
        case tab
        /// Moves to this field first, and types on only while it has the keyboard.
        case field(AXUIElement)
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// Stops as soon as another app comes to the front, so a secret cannot land elsewhere.
    /// `plan` is asked off the main thread once the target has the keyboard; nil when there is nowhere to type.
    static func type(into pid: pid_t, after launcher: String? = nil, plan: @escaping () -> [Step]?, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let source = CGEventSource(stateID: .hidSystemState)
            let held: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
            let deadline = Date().addingTimeInterval(launcher == nil ? 1.5 : 3)
            while !CGEventSource.flagsState(.combinedSessionState).isDisjoint(with: held), Date() < deadline {
                usleep(20_000)
            }

            func targetIsFront() -> Bool {
                DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
            }
            // a launcher says it is closed a moment before the app behind it is back in front, with the keyboard
            if launcher != nil, !targetIsFront() {
                // macOS may ignore activate() from an app that is not in front itself
                AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            }
            while let launcher, !targetIsFront() || hasKeyboard(launcher) {
                guard Date() < deadline else { return DispatchQueue.main.async { completion(false) } }
                usleep(20_000)
            }
            usleep(150_000)

            func press(key: CGKeyCode, text: [UniChar]) {
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
                    event?.flags = []
                    if !text.isEmpty { event?.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
                    // posting past the session taps keeps Vietnamese input tools
                    // (EVKey, OpenKey) from rewriting what is typed
                    event?.post(tap: .cgAnnotatedSessionEventTap)
                }
                usleep(6_000)
            }

            guard let steps = plan() else { return DispatchQueue.main.async { completion(false) } }
            var field: AXUIElement?
            var typed = ""
            var complete = true
            steps: for step in steps {
                switch step {
                case .field(let next):
                    // the keys still on their way would land in the next field or nowhere
                    if let field { SignInFields.waitFor(typed, in: field) }
                    guard targetIsFront(), SignInFields.focus(next, in: pid) else { complete = false; break steps }
                    field = next
                case .tab:
                    guard targetIsFront() else { complete = false; break steps }
                    press(key: CGKeyCode(kVK_Tab), text: [])
                    usleep(80_000)
                case .text(let text):
                    if let field, !SignInFields.hasFocus(field, in: pid) { complete = false; break steps }
                    typed = text
                    for character in text {
                        guard targetIsFront() else { complete = false; break steps }
                        press(key: 0, text: Array(String(character).utf16))
                    }
                }
            }
            DispatchQueue.main.async { completion(complete) }
        }
    }
}

private extension Typer {
    static func hasKeyboard(_ identifier: String) -> Bool {
        var focused: CFTypeRef?
        var pid = pid_t()
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &focused) == .success,
              let focused, AXUIElementGetPid(focused as! AXUIElement, &pid) == .success else { return false }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == identifier
    }
}

/// The frontmost app and, for browsers, the address of the page in front.
enum FrontApp {
    static func capture() -> (context: FrontContext, pid: pid_t?) {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return (FrontContext(), nil) }
        return describe(app)
    }

    static func describe(_ app: NSRunningApplication) -> (context: FrontContext, pid: pid_t?) {
        var context = FrontContext(appName: app.localizedName ?? "")
        if Typer.isTrusted, isBrowser(app) {
            context.pageURL = pageURL(pid: app.processIdentifier)
            // ready by the time an entry is chosen
            if context.pageURL == nil { SignInFields.wake(app.processIdentifier) }
        }
        return (context, app.processIdentifier)
    }

    private static var browsers: [String: Bool] = [:]

    /// Asking which apps open web pages reads every one of them, so the answer is kept.
    static func isBrowser(_ app: NSRunningApplication) -> Bool {
        guard let identifier = app.bundleIdentifier else { return false }
        if let known = browsers[identifier] { return known }
        let answer = opensWebPages(identifier)
        browsers[identifier] = answer
        return answer
    }

    private static func opensWebPages(_ identifier: String) -> Bool {
        guard let web = URL(string: "https://example.com") else { return false }
        return NSWorkspace.shared.urlsForApplications(toOpen: web).contains { Bundle(url: $0)?.bundleIdentifier == identifier }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// Breadth-first search for the web area of the focused window, within a small time budget.
    private static func pageURL(pid: pid_t) -> String? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.2)
        guard let window = attribute(application, kAXFocusedWindowAttribute) else { return nil }

        var queue = [window as! AXUIElement]
        var index = 0
        let deadline = Date().addingTimeInterval(0.4)
        while index < queue.count, index < 2000, Date() < deadline {
            let element = queue[index]
            index += 1
            // one round trip to the browser per element instead of two
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, [kAXRoleAttribute, kAXChildrenAttribute] as CFArray, [], &values) == .success,
                  let found = values as? [Any], found.count == 2 else { continue }
            if found[0] as? String == "AXWebArea",
               let url = attribute(element, "AXURL") as? URL, url.scheme?.hasPrefix("http") == true {
                return url.absoluteString
            }
            if let children = found[1] as? [AXUIElement] {
                queue += children
            }
        }
        return nil
    }
}

/// Copies a secret so clipboard managers skip it, and removes it again shortly after.
enum Clipboard {
    private static var ownedChange: Int?

    static func copy(_ secret: String, clearAfter seconds: TimeInterval = TimeInterval(Settings.clipboardSeconds)) -> Bool {
        let board = NSPasteboard.general
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(secret, forType: .string)
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        guard board.writeObjects([item]) else { return false }
        ownedChange = board.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { clear() }
        return true
    }

    static func clear() {
        guard let change = ownedChange, NSPasteboard.general.changeCount == change else { return }
        NSPasteboard.general.clearContents()
        ownedChange = nil
    }
}
