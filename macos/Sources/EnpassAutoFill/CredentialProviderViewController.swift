import AppKit
import AuthenticationServices
import CompanionCore
import SwiftUI

/// What macOS talks to. It passes questions to the app and answers back; it keeps nothing.
@objc(CredentialProviderViewController)
final class CredentialProviderViewController: ASCredentialProviderViewController {
    private static let work = DispatchQueue(label: "autofill", qos: .userInitiated)

    private lazy var picker = PickerModel(send: Self.send, launch: Self.openApp, finish: { [weak self] field, login, value in
        self?.complete(field, login, value)
    }, cancel: { [weak self] in self?.fail(.userCanceled) })

    private static func send(_ request: AutoFillRequest, _ answer: @escaping (AutoFillReply) -> Void) {
        work.async {
            let reply = AutoFill.socket().map { AutoFillClient(path: $0).send(request) }
                ?? AutoFillReply(ok: false, code: "failed", error: "Bản cài này thiếu cấu hình AutoFill.")
            DispatchQueue.main.async { answer(reply) }
        }
    }

    /// The app this extension is packed in: X.app/Contents/PlugIns/Y.appex
    private static func openApp() {
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard app.pathExtension == "app" else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    override func loadView() {
        view = NSHostingView(rootView: PickerView(picker: picker))
        preferredContentSize = NSSize(width: 420, height: 440)
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        picker.stop()
    }

    // MARK: the user opens the list

    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        picker.start(.password, sites: Self.sites(serviceIdentifiers))
    }

    override func prepareOneTimeCodeCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        picker.start(.totp, sites: Self.sites(serviceIdentifiers))
    }

    // MARK: the user picks a suggestion under the field

    override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
        guard let (field, uuid, sites) = Self.wanted(credentialRequest) else { return fail(.credentialIdentityNotFound) }
        Self.send(AutoFillRequest(action: "fill", sites: sites, field: field, uuid: uuid)) { [weak self] reply in
            if reply.ok, let value = reply.value {
                self?.complete(field, reply.login ?? "", value)
            } else {
                // macOS then calls prepareInterfaceToProvideCredential, where the user can unlock or choose
                self?.fail(.userInteractionRequired)
            }
        }
    }

    override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {
        guard let (field, uuid, sites) = Self.wanted(credentialRequest) else { return fail(.credentialIdentityNotFound) }
        picker.start(field, sites: sites, chosen: uuid)
    }

    // MARK: -

    private static func wanted(_ request: any ASCredentialRequest) -> (AutoFillRequest.Field, String, [String])? {
        let field: AutoFillRequest.Field
        switch request.type {
        case .password: field = .password
        case .oneTimeCode: field = .totp
        default: return nil // passkeys stay with Enpass
        }
        guard let uuid = request.credentialIdentity.recordIdentifier else { return nil }
        return (field, uuid, sites([request.credentialIdentity.serviceIdentifier]))
    }

    private static func sites(_ identifiers: [ASCredentialServiceIdentifier]) -> [String] {
        identifiers.compactMap { service in
            switch service.type {
            case .URL: return service.identifier
            case .domain: return "https://" + service.identifier
            default: return nil // an app without a website
            }
        }
    }

    private func complete(_ field: AutoFillRequest.Field, _ login: String, _ value: String) {
        picker.stop()
        switch field {
        case .password: extensionContext.completeRequest(withSelectedCredential: ASPasswordCredential(user: login, password: value))
        case .totp: extensionContext.completeOneTimeCodeRequest(using: ASOneTimeCodeCredential(code: value))
        }
    }

    private func fail(_ code: ASExtensionError.Code) {
        picker.stop()
        extensionContext.cancelRequest(withError: ASExtensionError(code))
    }
}
