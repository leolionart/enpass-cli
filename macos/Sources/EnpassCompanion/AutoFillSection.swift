import AuthenticationServices
import CompanionCore
import SwiftUI

/// Tells macOS which accounts exist, so it can suggest them under a field, and whether AutoFill is on.
final class AutoFillModel: ObservableObject {
    /// This build was signed for AutoFill and carries the extension.
    static let isAvailable = AutoFill.socket() != nil

    @Published private(set) var isOn = false
    @Published private(set) var notice = ""
    /// nil until a vault was read: what macOS has from before is left alone, also while the vault is locked.
    private var wanted: [AutoFillSuggestion]?
    private var published: [AutoFillSuggestion]?

    func publish(_ items: [VaultItem]) {
        wanted = AutoFillSuggestion.all(items)
        refresh()
    }

    func refresh() {
        ASCredentialIdentityStore.shared.getState { [weak self] state in
            let enabled = state.isEnabled
            DispatchQueue.main.async { self?.update(enabled) }
        }
    }

    private func update(_ enabled: Bool) {
        if isOn != enabled { isOn = enabled }
        // macOS forgets the list when the extension is turned off
        guard enabled else { return published = nil }
        guard let wanted, wanted != published else { return }
        published = wanted
        let identities = wanted.map { suggestion -> any ASCredentialIdentity in
            let service = ASCredentialServiceIdentifier(identifier: suggestion.host, type: .domain)
            switch suggestion.field {
            case .password: return ASPasswordCredentialIdentity(serviceIdentifier: service, user: suggestion.label, recordIdentifier: suggestion.uuid)
            case .totp: return ASOneTimeCodeCredentialIdentity(serviceIdentifier: service, label: suggestion.label, recordIdentifier: suggestion.uuid)
            }
        }
        ASCredentialIdentityStore.shared.replaceCredentialIdentities(identities) { [weak self] done, error in
            DispatchQueue.main.async {
                self?.notice = done ? "" : "macOS không nhận danh sách gợi ý: \(error?.localizedDescription ?? "không rõ lý do")"
                if !done { self?.published = nil }
            }
        }
    }

    func turnOn() {
        ASSettingsHelper.requestToTurnOnCredentialProviderExtension { [weak self] _ in self?.refresh() }
    }

    func openSettings() {
        ASSettingsHelper.openCredentialProviderAppSettings { [weak self] error in
            guard let error else { return }
            DispatchQueue.main.async { self?.notice = error.localizedDescription }
        }
    }
}

struct AutoFillSection: View {
    @ObservedObject var autoFill: AutoFillModel

    var body: some View {
        Section("AutoFill của macOS") {
            LabeledContent {
                if autoFill.isOn {
                    Button("Mở System Settings") { autoFill.openSettings() }
                } else {
                    Button("Bật…") { autoFill.turnOn() }
                }
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Safari và các app khác")
                        Text(autoFill.isOn ? "Đang bật" : "Chưa bật").font(.callout).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: autoFill.isOn ? "checkmark.circle.fill" : "circle").foregroundStyle(autoFill.isOn ? .green : .primary)
                }
            }
            Text("Điền mật khẩu và mã OTP. Khi bật, macOS giữ tên website và tài khoản (không có mật khẩu) để gợi ý cả lúc vault đang khóa.")
                .font(.callout).foregroundStyle(.secondary)
            if !autoFill.notice.isEmpty { Text(autoFill.notice).foregroundStyle(.secondary) }
        }
        .onAppear { autoFill.refresh() }
    }
}
