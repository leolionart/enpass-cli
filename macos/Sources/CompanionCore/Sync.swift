import Foundation

public struct SyncResult: Decodable, Equatable {
    public var incoming = 0
    public var outgoing = 0
    public var removedHere = 0
    public var removedThere = 0
    public var other = 0
    public var attachments = 0
    public var needsConfirmation = false

    private enum CodingKeys: String, CodingKey {
        case incoming, outgoing, other, attachments
        case removedHere = "removed_here", removedThere = "removed_there", needsConfirmation = "needs_confirmation"
    }

    public init() {}

    public var changesNothing: Bool { incoming == 0 && outgoing == 0 && other == 0 }

    public var summary: String {
        var lines = [changesNothing ? "Hai bên đã giống nhau." : "Nhận về \(incoming) mục, gửi lên \(outgoing) mục."]
        if other > 0 { lines.append("\(other) thay đổi khác (thư mục, icon…).") }
        if removedHere > 0 { lines.append("Trên máy này có \(removedHere) mục vào thùng rác hoặc bị xóa.") }
        if removedThere > 0 { lines.append("Trên cloud có \(removedThere) mục vào thùng rác hoặc bị xóa.") }
        if attachments > 0 { lines.append("\(attachments) tệp đính kèm phải tải bằng Enpass.") }
        return lines.joined(separator: "\n")
    }
}

public enum SyncFile {
    public static let name = "vault.enpassdbsync"

    /// Where Google Drive for desktop shows the folder Enpass makes: GoogleDrive-<account>/<My Drive>/Enpass.
    public static func find(home: String) -> [String] {
        let files = FileManager.default
        let root = home + "/Library/CloudStorage"
        let accounts = ((try? files.contentsOfDirectory(atPath: root)) ?? []).filter { $0.hasPrefix("GoogleDrive") }
        return accounts.flatMap { account in
            ((try? files.contentsOfDirectory(atPath: "\(root)/\(account)")) ?? []).map { "\(root)/\(account)/\($0)/Enpass/\(name)" }
        }
        .filter { files.fileExists(atPath: $0) }
        .sorted()
    }
}
