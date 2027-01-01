import Foundation

public struct HelperError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Talks to `enpass-cli serve`. The vault is unlocked only while that process lives,
/// so locking is simply ending it.
public final class HelperClient {
    private struct Request: Encodable {
        var id = 0
        let method: String
        var password: String?
        var uuid: String?
        var field: Int64?
        var title: String?
        var trashed: Bool?
        var item: ItemEdit?
        var payload: Data?
        var file: String?
        var preview: Bool?
        var confirmed: Bool?
        var passkey: PasskeyRequest?
        var changes: [IconChange]?
        var pictures: [Data]?
        var bulk: BulkEdit?
        var sets: [KeySet]?
        var renames: [RenameEntry]?
        var uuids: [String]?
        var remote: WebDAVSignIn?
        var sealed_remote: Data?
    }

    private struct Response: Decodable {
        let id: Int
        let ok: Bool
        var error: String?
        var items: [VaultItem]?
        var detail: ItemDetail?
        var secret: String?
        var totp: OneTimeCode?
        var history: [OldValue]?
        var folders: [VaultFolder]?
        var uuid: String?
        var data: Data?
        var sync: SyncResult?
        var passkeys: [PasskeyMatch]?
        var passkey: PasskeyResult?
        var repaired: Int?
    }

    private let executable: URL
    private var vaultPath: String?
    private let backupDirectory: URL?
    private let lockGuard = NSRecursiveLock()
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var buffer = Data()
    private var nextID = 0

    /// Without a backup folder the helper refuses every change to the vault.
    public init(executable: URL, vaultPath: String? = nil, backupDirectory: URL? = nil) {
        self.executable = executable
        self.vaultPath = vaultPath
        self.backupDirectory = backupDirectory
    }

    deinit { lock() }

    /// Switching vaults locks first: the running helper belongs to the old one.
    public func use(vaultPath: String?) {
        lockGuard.lock()
        defer { lockGuard.unlock() }
        lock()
        self.vaultPath = vaultPath
    }

    public var isUnlocked: Bool {
        lockGuard.lock()
        defer { lockGuard.unlock() }
        return process?.isRunning == true
    }

    public func unlock(password: String) throws {
        lockGuard.lock()
        defer { lockGuard.unlock() }
        lock()
        try start()
        do {
            _ = try send(Request(method: "unlock", password: password))
        } catch {
            lock()
            throw error
        }
    }

    /// A MAC only this unlocked vault can make.
    public func seal(_ data: Data) throws -> String {
        try send(Request(method: "seal", payload: data)).secret ?? ""
    }

    public func list() throws -> [VaultItem] {
        try send(Request(method: "list")).items ?? []
    }

    public func detail(uuid: String) throws -> ItemDetail {
        try required(send(Request(method: "detail", uuid: uuid)).detail)
    }

    /// The first password of an entry.
    public func secret(uuid: String) throws -> String {
        try required(send(Request(method: "secret", uuid: uuid)).secret)
    }

    public func reveal(uuid: String, field: Int64) throws -> String {
        try required(send(Request(method: "reveal", uuid: uuid, field: field)).secret)
    }

    public func oneTimeCode(uuid: String) throws -> OneTimeCode {
        try required(send(Request(method: "totp", uuid: uuid)).totp)
    }

    /// How Enpass stores the passkeys of an entry: types and lengths, no values.
    public func passkeyFormat(uuid: String) throws -> String {
        try required(send(Request(method: "passkey_format", uuid: uuid)).secret)
    }

    public func history(uuid: String, field: Int64) throws -> [OldValue] {
        try send(Request(method: "history", uuid: uuid, field: field)).history ?? []
    }

    public func folders() throws -> [VaultFolder] {
        try send(Request(method: "folders")).folders ?? []
    }

    public func customIcon(uuid: String) throws -> Data {
        try required(send(Request(method: "custom_icon", uuid: uuid)).data)
    }

    /// Gives entries their own pictures, all or none.
    public func setIcons(_ changes: [IconChange], pictures: [Data]) throws {
        _ = try send(Request(method: "set_icons", changes: changes, pictures: pictures))
    }

    @discardableResult
    public func save(_ edit: ItemEdit) throws -> String {
        try required(send(Request(method: "save", item: edit)).uuid)
    }

    public func passkeys(site: String) throws -> [PasskeyMatch] {
        try send(Request(method: "passkeys", title: site)).passkeys ?? []
    }

    public func createPasskey(_ request: PasskeyRequest) throws -> PasskeyResult {
        try required(send(Request(method: "create_passkey", passkey: request)).passkey)
    }

    /// All or none. The rest of their entries stays.
    public func removePasskeys(_ uuids: [String]) throws {
        _ = try send(Request(method: "remove_passkeys", uuids: uuids))
    }

    /// Adds what `from` holds to `into`, passkeys too, and moves `from` to the trash as it was.
    public func merge(_ from: String, into: String) throws {
        _ = try send(Request(method: "merge_items", uuids: [into, from]))
    }

    /// Changes the account name a passkey is shown with.
    public func renamePasskey(uuid: String, to user: String) throws {
        _ = try send(Request(method: "rename_passkey", uuid: uuid, title: user))
    }

    public func signPasskey(_ request: PasskeyRequest) throws -> PasskeyResult {
        try required(send(Request(method: "sign_passkey", passkey: request)).passkey)
    }

    public func setTrashed(uuid: String, _ trashed: Bool) throws {
        _ = try send(Request(method: "trash", uuid: uuid, trashed: trashed))
    }

    /// Applies one change to several entries, all or none, with one backup.
    public func change(_ edit: BulkEdit) throws {
        _ = try send(Request(method: "change_items", bulk: edit))
    }

    public func trash(_ uuids: [String]) throws { try change(BulkEdit(uuids: uuids, trashed: true)) }

    /// Changes titles and nothing else, all or none.
    public func rename(_ entries: [RenameEntry]) throws {
        _ = try send(Request(method: "rename", renames: entries))
    }

    /// Puts keys of one service into one entry and moves the old ones to the trash, all or none.
    public func merge(_ sets: [KeySet]) throws -> String {
        try required(send(Request(method: "merge_keys", sets: sets)).uuid)
    }

    /// Fixes pictures an older version of this app stored in a way that crashes Enpass. Does nothing, not even a backup, when there are none.
    public func repairPictures() throws -> Int {
        try send(Request(method: "repair")).repaired ?? 0
    }

    /// Permanently deletes an entry that is already in the trash.
    public func purge(uuid: String) throws {
        _ = try send(Request(method: "purge", uuid: uuid))
    }

    @discardableResult
    public func addFolder(_ title: String) throws -> String {
        try required(send(Request(method: "add_folder", title: title)).uuid)
    }

    /// Merges the vault with the copy Enpass keeps in a cloud folder.
    public func sync(file: String, preview: Bool, confirmed: Bool) throws -> SyncResult {
        try required(send(Request(method: "sync", file: file, preview: preview, confirmed: confirmed)).sync)
    }

    /// The same with a copy on WebDAV. Without one there, `confirmed` puts this vault there.
    public func sync(remote: Data, preview: Bool, confirmed: Bool) throws -> SyncResult {
        try required(send(Request(method: "sync", preview: preview, confirmed: confirmed, sealed_remote: remote)).sync)
    }

    /// Encrypts a sign-in so that only this vault, when open, can use it.
    public func seal(_ remote: WebDAVSignIn) throws -> Data {
        try required(send(Request(method: "seal_remote", remote: remote)).data)
    }

    /// Makes an empty vault, or gets the one on WebDAV, in the folder of this client, which must hold none.
    /// Returns the sealed sign-in of the latter.
    public func makeVault(name: String, password: String, from remote: WebDAVSignIn? = nil) throws -> Data? {
        lockGuard.lock()
        defer { lockGuard.unlock() }
        lock()
        try start()
        do {
            return try send(Request(method: remote == nil ? "init" : "join", password: password, title: name, remote: remote)).data
        } catch {
            lock()
            throw error
        }
    }

    public func lock() {
        lockGuard.lock()
        defer { lockGuard.unlock() }
        try? input?.close()
        // closing stdin lets a write in progress finish before the helper exits
        process = nil
        input = nil
        output = nil
        buffer = Data()
    }

    private func required<T>(_ value: T?) throws -> T {
        guard let value else { throw HelperError("helper không trả về dữ liệu") }
        return value
    }

    private func start() throws {
        let child = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        child.executableURL = executable
        var arguments = ["-log", "error"]
        if let vaultPath, !vaultPath.isEmpty { arguments += ["-vault", vaultPath] }
        child.arguments = arguments + ["serve"]
        var environment = ProcessInfo.processInfo.environment
        environment["ENPASS_BACKUP_DIR"] = backupDirectory?.path ?? ""
        child.environment = environment
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        // a write to a helper that already exited must fail, not kill the app
        signal(SIGPIPE, SIG_IGN)
        try child.run()
        process = child
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
    }

    private func send(_ request: Request) throws -> Response {
        lockGuard.lock()
        defer { lockGuard.unlock() }
        guard let input, let output else { throw HelperError("vault đang khóa") }

        nextID += 1
        var numbered = request
        numbered.id = nextID
        var line = try JSONEncoder().encode(numbered)
        line.append(0x0A)
        try input.write(contentsOf: line)

        var searched = buffer.startIndex
        while true {
            if let newline = buffer[searched...].firstIndex(of: 0x0A) {
                let response = try JSONDecoder().decode(Response.self, from: buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                guard response.id == nextID else { throw HelperError("helper trả lời sai thứ tự") }
                guard response.ok else { throw HelperError(response.error ?? "lỗi không rõ") }
                return response
            }
            let chunk = output.availableData
            if chunk.isEmpty {
                lock()
                throw HelperError("helper đã dừng, kiểm tra đường dẫn vault")
            }
            searched = buffer.endIndex
            buffer.append(chunk)
        }
    }
}
