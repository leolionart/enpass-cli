import Foundation

/// The kinds of entry and the fields a new one starts with. Field ids of logins
/// follow Enpass's own `login.default` template.
public struct ItemKind: Identifiable {
    public struct Template {
        public let uid: Int64
        public let type: String
        public let label: String
        public let secret: Bool
    }

    public let id: String
    public let name: String
    public let symbol: String
    public let iconFile: String
    public let fields: [Template]

    public var iconJSON: String { #"{"fav":"","image":{"file":"\#(iconFile)"},"type":1,"uuid":""}"# }

    private static func field(_ uid: Int64, _ type: String, _ label: String = "", secret: Bool = false) -> Template {
        Template(uid: uid, type: type, label: label, secret: secret || type == "password" || type == "totp")
    }

    public static let all: [ItemKind] = [
        ItemKind(id: "login", name: "Đăng nhập", symbol: "person.crop.circle", iconFile: "misc/login", fields: [
            field(10, "username"), field(12, "email"), field(11, "password"), field(13, "url"), field(14, "phone"), field(102, "totp")]),
        ItemKind(id: "password", name: "Mật khẩu", symbol: "key", iconFile: "misc/password_1", fields: [
            field(11, "password"), field(13, "url")]),
        ItemKind(id: "creditcard", name: "Thẻ", symbol: "creditcard", iconFile: "misc/finance", fields: [
            field(0, "text", "Chủ thẻ"), field(0, "text", "Số thẻ", secret: true), field(0, "text", "Hết hạn"),
            field(0, "password", "CVV"), field(0, "password", "PIN")]),
        ItemKind(id: "note", name: "Ghi chú", symbol: "note.text", iconFile: "misc/secure_note", fields: []),
        ItemKind(id: "identity", name: "Danh tính", symbol: "person.text.rectangle", iconFile: "misc/identity_card", fields: [
            field(0, "text", "Họ tên"), field(0, "text", "Ngày sinh"), field(0, "phone", "Điện thoại"),
            field(0, "email", "Email"), field(0, "text", "Địa chỉ")]),
        ItemKind(id: "finance", name: "Ngân hàng", symbol: "building.columns", iconFile: "misc/bank", fields: [
            field(0, "text", "Ngân hàng"), field(0, "text", "Số tài khoản"), field(10, "username"), field(11, "password"), field(13, "url")]),
        ItemKind(id: "computer", name: "Máy chủ & Wi-Fi", symbol: "server.rack", iconFile: "misc/server", fields: [
            field(0, "text", "Máy chủ"), field(10, "username"), field(11, "password"), field(0, "text", "Cổng")]),
        ItemKind(id: "license", name: "Bản quyền", symbol: "checkmark.seal", iconFile: "misc/software_license", fields: [
            field(0, "text", "Sản phẩm"), field(0, "text", "Khóa bản quyền", secret: true), field(12, "email")]),
        ItemKind(id: "travel", name: "Du lịch", symbol: "airplane", iconFile: "misc/passport", fields: [
            field(0, "text", "Số hộ chiếu / mã đặt chỗ"), field(0, "text", "Ngày hết hạn")]),
        ItemKind(id: "misc", name: "Khác", symbol: "square.grid.2x2", iconFile: "misc/security", fields: []),
    ]

    public static func of(_ category: String) -> ItemKind {
        all.first { $0.id == category } ?? all[all.count - 1]
    }

    public static let fieldTypes = ["text", "username", "email", "password", "url", "phone", "totp", "section"]

    public static func typeName(_ type: String) -> String {
        ["text": "Văn bản", "username": "Tài khoản", "email": "Email", "password": "Mật khẩu", "url": "Trang web",
         "phone": "Điện thoại", "totp": "Mã OTP", "section": "Tiêu đề nhóm", "pin": "PIN"][type] ?? type
    }
}
