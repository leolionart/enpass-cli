import AppKit
import CompanionCore
import SwiftUI

// `@State` and `@FocusState` are macros that ship only with Xcode, so views keep their
// state in models and focus text fields through AppKit.
struct Field: NSViewRepresentable {
    var secure = false
    let placeholder: String
    let text: String
    let focusToken: Int
    var size: CGFloat = 17
    var bezeled = false
    let onChange: (String) -> Void
    var onSubmit: () -> Void = {}

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var onChange: (String) -> Void = { _ in }
        var onSubmit: () -> Void = {}
        var focusToken = -1

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { onChange(field.stringValue) }
        }

        @objc func submit() { onSubmit() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextField {
        let field: NSTextField = secure ? NSSecureTextField() : NSTextField()
        field.placeholderString = placeholder
        field.font = .systemFont(ofSize: size)
        field.isBezeled = bezeled
        field.bezelStyle = .roundedBezel
        field.drawsBackground = false
        field.focusRingType = bezeled ? .default : .none
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submit)
        (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.onChange = onChange
        context.coordinator.onSubmit = onSubmit
        if field.stringValue != text { field.stringValue = text }
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
    }
}

/// A coloured initial, stable for a given title.
struct Avatar: View {
    let title: String
    var size: CGFloat = 30

    private static let colors: [Color] = [.blue, .teal, .indigo, .orange, .pink, .purple, .green, .brown]

    var body: some View {
        let sum = title.unicodeScalars.reduce(0) { ($0 &+ Int($1.value)) % 9973 }
        Text(title.first.map { String($0).uppercased() } ?? "?")
            .font(.system(size: size * 0.48, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Self.colors[sum % Self.colors.count].gradient, in: RoundedRectangle(cornerRadius: size * 0.26))
    }
}

/// The unlock form, shared by the quick panel and the main window.
struct LockView: View {
    @ObservedObject var model: AppModel
    /// Offered when this Mac has no vault yet.
    var showGuide: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("Vault đang khóa").font(.title.weight(.bold))
            Field(secure: true, placeholder: "Master password", text: model.password, focusToken: model.focusToken,
                  size: 16, onChange: { model.password = $0 }, onSubmit: { model.unlockWithPassword() })
                .id("password")
                .frame(width: 280, height: 22)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .glassEffect(.regular.interactive(), in: Capsule())
            Toggle("Lần sau mở khóa bằng \(QuickUnlock.methodName)",
                   isOn: Binding(get: { model.enableQuickUnlock }, set: { model.enableQuickUnlock = $0 }))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("Mở khóa") { model.unlockWithPassword() }
                    .buttonStyle(.glassProminent)
                    .disabled(model.busy || model.password.isEmpty)
                if model.quickEnrolled {
                    Button("Dùng \(QuickUnlock.methodName)") { model.unlockQuickly() }.buttonStyle(.glass).disabled(model.busy)
                }
            }
            .controlSize(.large)
            if model.busy { ProgressView().controlSize(.small) }
            if !model.message.isEmpty && !model.busy {
                Text(model.message).font(.callout).foregroundStyle(.orange)
                    .multilineTextAlignment(.center).frame(maxWidth: 420)
            }
            if model.blocked {
                Button("Cấp quyền đọc vault…") { model.needsVaultAccess() }.buttonStyle(.glass)
            }
            Button {
                Dialog.afterClick { model.chooseVault() }
            } label: {
                Label(VaultLocation.resolve(chosen: model.vaultPath, home: NSHomeDirectory())
                        .map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Chọn thư mục vault…",
                      systemImage: "folder")
                    .lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(.link)
            .frame(maxWidth: 440)
            if let showGuide, VaultLocation.resolve(chosen: model.vaultPath, home: NSHomeDirectory()).map(VaultLocation.exists) != true {
                Button("Chưa có vault? Xem hướng dẫn") { showGuide() }.buttonStyle(.link)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
