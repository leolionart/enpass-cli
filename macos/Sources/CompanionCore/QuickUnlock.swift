import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Keeps the master password encrypted to a key that never leaves the Secure Enclave.
/// Nothing is stored in the Keychain: the file holds an opaque key handle that only
/// this Mac's Secure Enclave can use, and only after the user authenticates.
public struct QuickUnlock {
    public struct Sealed: Codable, Equatable {
        public var vault: String
        public var enclaveKey: Data
        public var ephemeralPublicKey: Data
        public var box: Data
    }

    private let file: URL
    private let vault: String

    public init(directory: URL, vault: String) {
        self.file = directory.appendingPathComponent("quickunlock.json")
        self.vault = vault
    }

    public static var hasTouchID: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    public static var methodName: String {
        hasTouchID ? "Touch ID" : "Apple Watch / mật khẩu đăng nhập Mac"
    }

    public var isEnrolled: Bool { (try? load()) != nil }

    public func enroll(password: String) throws {
        // Touch ID only when it exists (and re-enrolling a finger invalidates the key),
        // otherwise any way macOS has of confirming the owner
        let factor: SecAccessControlCreateFlags = Self.hasTouchID ? .biometryCurrentSet : .userPresence
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, factor], &error) else {
            throw HelperError("không tạo được access control")
        }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let (ephemeral, box) = try Self.seal(password, to: key.publicKey)
        let sealed = Sealed(vault: vault, enclaveKey: key.dataRepresentation, ephemeralPublicKey: ephemeral, box: box)

        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(sealed).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Blocks while macOS shows its authentication prompt: call off the main thread.
    public func password(reason: String) throws -> String {
        let sealed = try load()
        let context = LAContext()
        context.localizedReason = reason
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: sealed.enclaveKey, authenticationContext: context)
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: sealed.ephemeralPublicKey)
        return try Self.open(sealed.box, secret: key.sharedSecretFromKeyAgreement(with: peer))
    }

    public func forget() {
        try? FileManager.default.removeItem(at: file)
    }

    private func load() throws -> Sealed {
        let sealed = try JSONDecoder().decode(Sealed.self, from: Data(contentsOf: file))
        guard sealed.vault == vault else { throw HelperError("mở khóa nhanh thuộc về vault khác") }
        return sealed
    }

    static func seal(_ password: String, to publicKey: P256.KeyAgreement.PublicKey) throws -> (ephemeral: Data, box: Data) {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: publicKey)
        let box = try AES.GCM.seal(Data(password.utf8), using: symmetricKey(secret))
        return (ephemeral.publicKey.x963Representation, box.combined!)
    }

    static func open(_ box: Data, secret: SharedSecret) throws -> String {
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: box), using: symmetricKey(secret))
        guard let password = String(data: data, encoding: .utf8) else { throw HelperError("dữ liệu mở khóa nhanh bị hỏng") }
        return password
    }

    private static func symmetricKey(_ secret: SharedSecret) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("enpass-companion/quickunlock/v1".utf8), outputByteCount: 32)
    }
}
