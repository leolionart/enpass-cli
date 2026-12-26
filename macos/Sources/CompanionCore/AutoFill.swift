import Darwin
import Foundation
import Security

/// The AutoFill extension of macOS runs in a sandbox of its own and never sees the vault: it asks the app
/// over a socket in the folder both share. Only a build signed for AutoFill has that folder.
public enum AutoFill {
    /// The build script writes the shared folder's name into both Info.plists.
    public static let groupKey = "AutoFillGroup"

    /// nil when this build was not signed for AutoFill.
    public static func socket(_ bundle: Bundle = .main) -> String? {
        guard let group = bundle.object(forInfoDictionaryKey: groupKey) as? String, !group.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("autofill.sock").path
    }

    /// The identifier of the extension inside the app.
    public static func extensionIdentifier(app: String) -> String { app + ".autofill" }
}

public struct AutoFillRequest: Codable, Equatable {
    public enum Field: String, Codable { case password, totp }

    /// status, unlock, open, list, search or fill
    public var action: String
    /// Addresses of what is asking, empty when macOS does not know.
    public var sites: [String]
    public var field: Field
    public var uuid: String?
    public var query: String?
    /// The user saw that the entry is saved for something else and chose it anyway.
    public var confirmed: Bool?

    public init(action: String, sites: [String] = [], field: Field = .password, uuid: String? = nil, query: String? = nil, confirmed: Bool? = nil) {
        self.action = action
        self.sites = sites
        self.field = field
        self.uuid = uuid
        self.query = query
        self.confirmed = confirmed
    }
}

public struct AutoFillReply: Codable, Equatable {
    public struct Entry: Codable, Equatable, Identifiable {
        public var uuid: String
        public var title: String
        public var login: String
        public var host: String
        /// Not saved for what is asking.
        public var other: Bool
        public var id: String { uuid }

        public init(uuid: String, title: String, login: String, host: String, other: Bool) {
            self.uuid = uuid
            self.title = title
            self.login = login
            self.host = host
            self.other = other
        }
    }

    public var ok: Bool
    public var code: String?
    public var error: String?
    public var items: [Entry]?
    public var login: String?
    public var value: String?

    public init(ok: Bool, code: String? = nil, error: String? = nil) {
        self.ok = ok
        self.code = code
        self.error = error
    }

    static func refuse(_ code: String, _ error: String) -> AutoFillReply { AutoFillReply(ok: false, code: code, error: error) }
}

/// Decides what the extension gets. Turning it on in System Settings is the user's permission;
/// that it is our extension asking is checked before a request gets here.
public final class AutoFillService {
    private let unlocked: () -> Bool
    private let items: () throws -> [VaultItem]
    private let secret: (_ uuid: String, _ field: String) throws -> String
    private var index = SearchIndex([])
    public var onUnlock: () -> Void = {}
    public var onOpen: () -> Void = {}
    public var onFill: (_ item: VaultItem, _ field: AutoFillRequest.Field) -> Void = { _, _ in }

    public init(unlocked: @escaping () -> Bool, items: @escaping () throws -> [VaultItem],
                secret: @escaping (_ uuid: String, _ field: String) throws -> String) {
        self.unlocked = unlocked
        self.items = items
        self.secret = secret
    }

    public func handle(_ request: AutoFillRequest) -> AutoFillReply {
        if request.action == "open" {
            onOpen()
            return AutoFillReply(ok: true)
        }
        guard unlocked() else {
            index = SearchIndex([])
            if request.action == "unlock" {
                onUnlock()
                return AutoFillReply(ok: true)
            }
            return .refuse("locked", "Vault đang khóa.")
        }
        do {
            switch request.action {
            case "status", "unlock":
                return AutoFillReply(ok: true)
            case "list":
                var reply = AutoFillReply(ok: true)
                reply.items = try usable(request.field).compactMap { item in Self.best(request.sites, item).map { (item, $0) } }
                    .sorted { a, b in
                        if a.1.match != b.1.match { return a.1.match == .exact }
                        if a.0.favorite != b.0.favorite { return a.0.favorite }
                        if a.0.lastUsed != b.0.lastUsed { return a.0.lastUsed > b.0.lastUsed }
                        return a.0.title < b.0.title
                    }
                    .prefix(50).map { Self.entry($0.0, host: $0.1.host, other: false) }
                return reply
            case "search":
                return try search(request)
            case "fill":
                guard let item = try usable(request.field).first(where: { $0.uuid == request.uuid }) else {
                    return .refuse("no_match", "Không còn mục này trong vault.")
                }
                // checked here again, whatever the extension showed
                guard Self.best(request.sites, item) != nil || request.confirmed == true else {
                    return .refuse("other", "Mục này không được lưu cho nơi đang hỏi.")
                }
                var reply = AutoFillReply(ok: true)
                reply.login = item.login
                reply.value = try secret(item.uuid, request.field.rawValue)
                onFill(item, request.field)
                return reply
            default:
                return .refuse("failed", "Yêu cầu không hợp lệ.")
            }
        } catch {
            return .refuse("failed", error.localizedDescription)
        }
    }

    private func usable(_ field: AutoFillRequest.Field) throws -> [VaultItem] {
        try items().filter { !$0.trashed && (field == .totp ? $0.hasTOTP : $0.hasPassword) }
    }

    private func search(_ request: AutoFillRequest) throws -> AutoFillReply {
        var reply = AutoFillReply(ok: true)
        reply.items = []
        let query = request.query ?? ""
        guard query.count <= 200, !query.trimmingCharacters(in: .whitespaces).isEmpty else { return reply }
        index = SearchIndex(try items(), reusing: index)
        reply.items = index.rank(query: query, context: FrontContext(pageURL: request.sites.first), limit: 30) {
            !$0.trashed && (request.field == .totp ? $0.hasTOTP : $0.hasPassword)
        }.map { ranked in
            let match = Self.best(request.sites, ranked.item)
            return Self.entry(ranked.item, host: match?.host ?? ranked.item.urls.lazy.compactMap(Matching.host(of:)).first ?? "", other: match == nil)
        }
        return reply
    }

    private static func best(_ sites: [String], _ item: VaultItem) -> (match: SiteMatch, host: String)? {
        let found = sites.compactMap { SiteMatch.best(page: $0, item: item) }
        return found.first { $0.match == .exact } ?? found.first
    }

    private static func entry(_ item: VaultItem, host: String, other: Bool) -> AutoFillReply.Entry {
        .init(uuid: item.uuid, title: item.title, login: item.login, host: host, other: other)
    }
}

/// What macOS may suggest under a field before anything is asked of the app: names, never secrets.
public struct AutoFillSuggestion: Equatable {
    public var uuid: String
    public var host: String
    /// The account, or for a one-time code the entry it belongs to.
    public var label: String
    public var field: AutoFillRequest.Field

    public static func all(_ items: [VaultItem]) -> [AutoFillSuggestion] {
        items.filter { !$0.trashed }.flatMap { item -> [AutoFillSuggestion] in
            var seen = Set<String>()
            let hosts = item.urls.compactMap(Matching.host(of:)).filter { seen.insert($0).inserted }
            return hosts.flatMap { host -> [AutoFillSuggestion] in
                var found: [AutoFillSuggestion] = []
                if item.hasPassword, !item.login.isEmpty { found.append(.init(uuid: item.uuid, host: host, label: item.login, field: .password)) }
                if item.hasTOTP { found.append(.init(uuid: item.uuid, host: host, label: item.login.isEmpty ? item.title : item.login, field: .totp)) }
                return found
            }
        }
    }
}

/// Who a program is signed as, asked of the kernel's token for it: unlike a process number, that is never reused.
public struct SignedPeer {
    private let requirement: SecRequirement

    /// Only code with this identifier from the same Apple developer team as this app. nil when the app has no team.
    public init?(identifier: String, team: String? = SignedPeer.ownTeam) {
        func isPlain(_ text: String) -> Bool {
            !text.isEmpty && text.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-") }
        }
        guard let team, isPlain(team), isPlain(identifier) else { return nil }
        self.init(requirement: "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\"")
    }

    init?(requirement text: String) {
        var made: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &made) == errSecSuccess, let made else { return nil }
        requirement = made
    }

    func accepts(token: Data) -> Bool {
        var code: SecCode?
        guard !token.isEmpty, SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: token] as CFDictionary, [], &code) == errSecSuccess,
              let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    public static var ownTeam: String? {
        var code: SecCode?
        var file: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
              SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}

/// The extension's side of the socket. Waits for the answer, so call it off the main thread.
public struct AutoFillClient {
    private let path: String
    public init(path: String) { self.path = path }

    public func send(_ request: AutoFillRequest) -> AutoFillReply {
        let absent = AutoFillReply.refuse("not_running", "Enpass Companion chưa chạy.")
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path), var line = try? JSONEncoder().encode(request) else {
            return .refuse("failed", "Không tạo được yêu cầu.")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        line.append(0x0A)

        let connection = socket(AF_UNIX, SOCK_STREAM, 0)
        guard connection >= 0 else { return absent }
        defer { close(connection) }
        var on: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 15, tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(connection, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return absent }

        let sent = line.withUnsafeBytes { buffer -> Bool in
            var done = 0
            while done < buffer.count {
                let count = write(connection, buffer.baseAddress! + done, buffer.count - done)
                if count <= 0 { return false }
                done += count
            }
            return true
        }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while sent, data.last != 0x0A {
            let count = read(connection, &chunk, chunk.count)
            if count <= 0 { break }
            data.append(contentsOf: chunk[0..<count])
        }
        return (try? JSONDecoder().decode(AutoFillReply.self, from: data)) ?? .refuse("failed", "Enpass Companion không trả lời.")
    }
}
