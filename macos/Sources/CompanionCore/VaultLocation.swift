import Foundation

public enum VaultLocation {
    public enum Status: Equatable {
        case ready
        /// The folder holds no Enpass vault.
        case missing
        /// The vault is there but macOS does not let this app read it.
        case denied
    }

    public static func candidates(home: String) -> [String] {
        ["Library/Containers/in.sinew.Enpass-Desktop/Data/Documents/Vaults/primary",
         "Documents/Enpass/Vaults/primary"].map { home + "/" + $0 }
    }

    /// The folder the user chose, otherwise the first default location holding a vault.
    public static func resolve(chosen: String?, home: String) -> String? {
        if let chosen, !chosen.isEmpty { return chosen }
        return candidates(home: home).first { FileManager.default.fileExists(atPath: $0 + "/vault.enpassdb") }
    }

    /// Both files of a vault are there. Reads nothing, so macOS does not ask for permission.
    public static func exists(_ folder: String) -> Bool {
        ["/vault.enpassdb", "/vault.json"].allSatisfy { FileManager.default.fileExists(atPath: folder + $0) }
    }

    /// Accepts the vault folder itself or a parent such as `Vaults` or `Enpass`.
    public static func normalize(_ folder: String) -> String? {
        ["", "/primary", "/Vaults/primary"].map { folder + $0 }
            .first { FileManager.default.fileExists(atPath: $0 + "/vault.enpassdb") }
    }

    /// Reads the vault, which is what makes macOS ask for permission the first time.
    public static func check(_ folder: String) -> Status {
        guard FileManager.default.fileExists(atPath: folder + "/vault.enpassdb") else { return .missing }
        do {
            _ = try Data(contentsOf: URL(fileURLWithPath: folder + "/vault.json"))
            let database = try FileHandle(forReadingFrom: URL(fileURLWithPath: folder + "/vault.enpassdb"))
            _ = try database.read(upToCount: 16)
            try database.close()
            return .ready
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return .missing
        } catch {
            return .denied
        }
    }
}
