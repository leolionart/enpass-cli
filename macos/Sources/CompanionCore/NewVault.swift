import Foundation

public struct WebDAVSignIn: Codable, Equatable {
    public var url = ""
    public var user = ""
    public var password = ""
    public init(url: String = "", user: String = "", password: String = "") {
        (self.url, self.user, self.password) = (url, user, password)
    }

    public var trimmed: WebDAVSignIn {
        WebDAVSignIn(url: url.trimmingCharacters(in: .whitespacesAndNewlines), user: user.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
    }

    public var isComplete: Bool { !trimmed.url.isEmpty && !trimmed.user.isEmpty && !password.isEmpty }
}

/// The WebDAV copy a vault is merged with. The password is encrypted to a key only the open vault gives.
public struct SyncRemote: Codable, Equatable {
    public var url: String
    public var user: String
    public var sealed: Data
    public init(url: String, user: String, sealed: Data) {
        (self.url, self.user, self.sealed) = (url, user, sealed)
    }
}

public enum NewVault {
    /// The helper refuses shorter ones.
    public static let minPasswordLength = 8

    /// A folder for one more vault of this app.
    public static func freeFolder(in home: String) -> String {
        let root = home + "/Vaults/"
        var number = 1
        while FileManager.default.fileExists(atPath: root + "vault-\(number)") { number += 1 }
        return root + "vault-\(number)"
    }
}

/// What the helper reports, in the language of the app.
public enum HelperMessage {
    private static let known = [
        ("does not open with this master password", "Không mở được vault bằng master password này."),
        ("does not open with", "Không mở được bản trên cloud bằng master password này: file của vault khác, hoặc mật khẩu đã đổi trên thiết bị khác."),
        ("belongs to another vault", "Ở đó là một vault khác. Mỗi vault cần một địa chỉ riêng."),
        ("not completely downloaded", "File trên cloud chưa tải xong. App sẽ thử lại."),
        ("not an Enpass sync file", "Đây không phải file đồng bộ của Enpass."),
        ("another version of Enpass", "Bản trên cloud do phiên bản Enpass khác ghi. Hãy cập nhật Enpass trên mọi thiết bị."),
        ("different structure", "Hai bản vault có cấu trúc khác nhau. Hãy cập nhật Enpass trên mọi thiết bị."),
        ("changed during the sync", "Bản trên cloud vừa đổi trong lúc đồng bộ. App sẽ gộp ở lần sau."),
        ("different key on each side", "Có một mục mang khóa mã hóa khác nhau ở hai bên nên app dừng lại, không ghi gì."),
        ("no vault at this address", "Chưa có vault nào ở địa chỉ này. Hãy xem lại địa chỉ."),
        ("could not reach the WebDAV", "Không kết nối được máy chủ WebDAV. Hãy xem lại địa chỉ và mạng."),
        ("WebDAV server broke off", "Mất kết nối giữa chừng với máy chủ WebDAV."),
        ("accept this user name or password", "Máy chủ WebDAV không nhận tài khoản hoặc mật khẩu này."),
        ("sends to another address", "Máy chủ WebDAV chuyển sang địa chỉ khác. Hãy dùng thẳng địa chỉ đó."),
        ("must start with https", "Địa chỉ phải bắt đầu bằng https://, nếu không mật khẩu có thể bị đọc trộm trên đường truyền."),
        ("not a web address", "Địa chỉ này không đúng dạng https://…"),
        ("neither a password nor a query", "Địa chỉ không được chứa mật khẩu hay dấu ?."),
        ("folder in this web address does not exist", "Thư mục trong địa chỉ này chưa có trên máy chủ WebDAV."),
        ("connect again", "Thông tin WebDAV đã lưu không thuộc vault này. Hãy kết nối lại."),
        ("vault in this folder already", "Thư mục này đã có vault."),
        ("name of the vault is too long", "Tên vault quá dài."),
    ]

    public static func explain(_ error: String) -> String { known.first { error.contains($0.0) }?.1 ?? error }
}
