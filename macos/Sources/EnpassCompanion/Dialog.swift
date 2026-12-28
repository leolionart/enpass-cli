import AppKit
import Carbon.HIToolbox
import CompanionCore
import SwiftUI

/// The panel every question and notice of the app floats on, the same glass as the quick panel.
class GlassPanel: NSPanel {
    init<Content: View>(_ content: Content, radius: CGFloat = 26, activating: Bool = false) {
        // these hold sentences to read, over any page, also while another app has the keyboard
        let host = NSHostingView(rootView: content
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.75))
            .environment(\.controlActiveState, .active))
        host.safeAreaRegions = []
        let frame = NSRect(origin: .zero, size: host.fittingSize)
        super.init(contentRect: frame, styleMask: activating ? [.borderless] : [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        let glass = NSGlassEffectView(frame: frame)
        glass.cornerRadius = radius
        glass.contentView = host
        contentView = glass
    }
}

/// A question in the look of the app, in place of `NSAlert`. Runs on the main thread until it is answered.
struct Dialog {
    enum Picture {
        case symbol(String, Color)
        case item(VaultItem)
        case image(NSImage)
        /// The running app of this name, with a small symbol on it.
        case app(String, badge: String)
    }

    struct Row {
        var picture: Picture
        var title: String
        var detail = ""
    }

    struct Button {
        enum Role { case plain, destructive }
        var title: String
        var role = Role.plain
        /// On the other side, away from the usual answers.
        var aside = false
    }

    var picture: Picture
    var title: String
    var text = ""
    var facts: [(label: String, value: String)] = []
    var rows: [Row] = []
    /// The rows are answers to choose from, not only a list to read.
    var choosing = true
    /// Shows a text field with this placeholder.
    var input: String?
    /// The last one is the most likely answer, at the right.
    var buttons: [Button]
    /// Pressed by Return, and drawn as such.
    var onReturn: Int
    var onEscape: Int

    struct Answer {
        var button: Int
        var row: Int
        var text: String
    }

    /// `visiting`: another app was in use, and gets the keyboard back.
    func ask(icons: IconStore? = nil, visiting: Bool = false) -> Answer {
        let state = DialogState()
        let panel = DialogPanel(DialogView(dialog: self, state: state, icons: icons), radius: 26, activating: true)
        panel.dialog = self
        panel.state = state
        panel.title = title
        panel.setAccessibilitySubrole(.dialog)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let over = visiting ? screen?.visibleFrame : NSApp.keyWindow?.frame ?? screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: over.midX - panel.frame.width / 2, y: over.midY - panel.frame.height / 2 + over.height * 0.08))
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        // no button has the keyboard at first, or a stray space would press it
        if input == nil { panel.makeFirstResponder(nil) }
        let code = NSApp.runModal(for: panel).rawValue
        panel.orderOut(nil)
        if visiting, !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.closable) }) { NSApp.hide(nil) }
        return Answer(button: buttons.indices.contains(code) ? code : onEscape, row: state.row, text: state.text)
    }

    /// Runs what may ask something. SwiftUI holds back every click until the button action that is running returns, so a
    /// dialog opened inside one shows up but its own buttons do nothing.
    static func afterClick(_ action: @escaping () -> Void) { RunLoop.main.perform(action) }

    static func answer(_ button: Int) { NSApp.stopModal(withCode: NSApplication.ModalResponse(button)) }
}

private final class DialogState: ObservableObject {
    @Published var row = 0
    @Published var text = ""
}

private final class DialogPanel: GlassPanel {
    var dialog: Dialog?
    var state: DialogState?
    private let shown = ProcessInfo.processInfo.systemUptime

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let dialog, let state, handle(event, dialog, state) { return }
        super.sendEvent(event)
    }

    private func handle(_ event: NSEvent, _ dialog: Dialog, _ state: DialogState) -> Bool {
        // let an input method finish composing (Vietnamese typing) before acting on keys
        if let editor = firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        // typed for the app this came up over
        if event.isARepeat || event.timestamp - shown < 0.5, dialog.input == nil { return true }
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            Dialog.answer(dialog.onReturn)
        case kVK_Escape:
            Dialog.answer(dialog.onEscape)
        case kVK_DownArrow where dialog.rows.count > 1:
            state.row = min(state.row + 1, dialog.rows.count - 1)
        case kVK_UpArrow where dialog.rows.count > 1:
            state.row = max(state.row - 1, 0)
        default:
            return false
        }
        return true
    }
}

private struct DialogView: View {
    let dialog: Dialog
    @ObservedObject var state: DialogState
    let icons: IconStore?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                PictureView(picture: dialog.picture, icons: icons, size: 48)
                VStack(alignment: .leading, spacing: 5) {
                    Text(dialog.title).font(.title3.weight(.semibold))
                    if !dialog.text.isEmpty { Text(dialog.text).font(.callout).foregroundStyle(.secondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            }
            if !dialog.facts.isEmpty { facts }
            if !dialog.rows.isEmpty { rows }
            if let placeholder = dialog.input {
                Field(placeholder: placeholder, text: state.text, focusToken: 0, size: 15, onChange: { state.text = $0 })
                    .frame(height: 20)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.primary.opacity(0.07), in: Capsule())
            }
            HStack(spacing: 10) {
                ForEach(dialog.buttons.indices.filter { dialog.buttons[$0].aside }, id: \.self, content: button)
                Spacer(minLength: 0)
                ForEach(dialog.buttons.indices.filter { !dialog.buttons[$0].aside }, id: \.self, content: button)
            }
            .controlSize(.large)
        }
        .padding(22)
        .frame(width: 440)
    }

    @ViewBuilder private func button(_ index: Int) -> some View {
        let item = dialog.buttons[index]
        if index == dialog.onReturn {
            Button(item.title) { Dialog.answer(index) }.buttonStyle(.glassProminent).tint(item.role == .destructive ? .red : .accentColor)
        } else {
            Button(item.title) { Dialog.answer(index) }.buttonStyle(.glass)
        }
    }

    private var facts: some View {
        ScrollView {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(dialog.facts.indices, id: \.self) { index in
                    GridRow {
                        Text(dialog.facts[index].label).foregroundStyle(.secondary)
                        Text(dialog.facts[index].value).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .font(.callout)
            .padding(12)
        }
        .frame(maxHeight: 220)
        .fixedSize(horizontal: false, vertical: true)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var rows: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(dialog.rows.indices, id: \.self) { index in row(index).id(index) }
                }
                .padding(4)
            }
            .frame(maxHeight: 250)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: state.row) { scroller.scrollTo(state.row) }
        }
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func row(_ index: Int) -> some View {
        let row = dialog.rows[index]
        let chosen = state.row == index
        let choosing = dialog.choosing && dialog.rows.count > 1
        return Button { state.row = index } label: {
            HStack(spacing: 11) {
                PictureView(picture: row.picture, icons: icons, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if !row.detail.isEmpty { Text(row.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 8)
                if choosing {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(chosen && choosing ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        // the arrow keys choose, and the tick shows it
        .focusable(false)
        .accessibilityAddTraits(chosen && dialog.choosing ? .isSelected : [])
    }
}

private struct PictureView: View {
    let picture: Dialog.Picture
    let icons: IconStore?
    let size: CGFloat

    var body: some View {
        switch picture {
        case .symbol(let name, let color): tile(name, color)
        case .item(let item):
            if let icons { ItemIcon(item: item, icons: icons, size: size) } else { Avatar(title: item.title, size: size) }
        case .image(let image):
            Image(nsImage: image).resizable().scaledToFit().frame(width: size, height: size)
        case .app(let name, let badge):
            if let icon = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name })?.icon {
                Image(nsImage: icon).resizable().frame(width: size, height: size)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: badge).font(.system(size: size * 0.24, weight: .bold)).foregroundStyle(.white)
                            .frame(width: size * 0.46, height: size * 0.46)
                            .background(Color.accentColor.gradient, in: Circle())
                            .offset(x: 4, y: 4)
                    }
            } else {
                tile(badge, .accentColor)
            }
        }
    }

    private func tile(_ name: String, _ color: Color) -> some View { SymbolTile(name: name, color: color, size: size) }
}

/// A white symbol on a coloured square, like the icons of System Settings.
struct SymbolTile: View {
    let name: String
    let color: Color
    let size: CGFloat

    var body: some View {
        Image(systemName: name)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}
