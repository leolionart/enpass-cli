import Foundation

/// A permission the user gave an agent, kept until they take it back.
public struct Grant: Codable, Equatable, Identifiable {
    public var agent: String
    /// What the agent's program is, so another program using its name gets nothing.
    public var program: String
    /// Nil means every entry.
    public var entry: String?
    public var title: String
    public var since: Date

    public var id: String { [agent, program, entry ?? "*"].joined(separator: "\u{0}") }

    /// What everything that runs as this user may have while the vault is open. Not for browsers and AutoFill, which are
    /// asked about by themselves. Kept with the sealed grants, so no program can switch it on by editing a file.
    public enum Shared: String, CaseIterable {
        case everything
        /// Entries made for scripts, titled `service/account`.
        case scriptKeys
        /// Adding entries. Changing one is never possible this way.
        case adding
    }

    public static func shared(_ what: Shared, since: Date = Date()) -> Grant {
        Grant(agent: "*", program: "*", entry: "shared:" + what.rawValue, title: "", since: since)
    }

    public var shared: Shared? {
        guard agent == "*", program == "*", let entry, entry.hasPrefix("shared:") else { return nil }
        return Shared(rawValue: String(entry.dropFirst(7)))
    }

    /// Whether this title follows the convention for script keys, `service/account`.
    public static func isScriptKey(_ title: String) -> Bool {
        let parts = title.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty && !$0.contains(where: \.isWhitespace) }
    }

    public init(agent: String, program: String, entry: String?, title: String, since: Date = Date()) {
        self.agent = agent
        self.program = program
        self.entry = entry
        self.title = title
        self.since = since
    }
}

/// The permissions on disk, sealed with a key only the unlocked vault can produce,
/// so editing the file does not grant anything.
public final class GrantStore {
    private struct Sealed: Codable {
        var payload: Data
        var mac: String
    }

    private let file: URL?
    private let seal: (Data) throws -> String
    private var grants: [Grant] = []
    /// Memory is ahead of the file: a change was made while the vault was locked.
    private var unsaved = false
    private let guardGrants = NSLock()
    private var read = false

    public init(file: URL? = nil, seal: @escaping (Data) throws -> String = { _ in "" }) {
        self.file = file
        self.seal = seal
    }

    public var all: [Grant] {
        guardGrants.lock()
        defer { guardGrants.unlock() }
        return grants
    }

    /// Whether the saved grants were read since the app started, which takes an open vault.
    public var isLoaded: Bool {
        guardGrants.lock()
        defer { guardGrants.unlock() }
        return read || file == nil
    }

    public func allows(agent: String, program: String, entry: String) -> Bool {
        !program.isEmpty && all.contains { $0.agent == agent && $0.program == program && ($0.entry == nil || $0.entry == entry) }
    }

    public func shares(_ what: Grant.Shared) -> Bool { all.contains { $0.shared == what } }

    /// What this agent may have without a question: every entry, or those that pass.
    func open(agent: String, program: String) -> (everything: Bool, keys: Bool) {
        let everything = shares(.everything)
            || (!program.isEmpty && all.contains { $0.agent == agent && $0.program == program && $0.entry == nil })
        return (everything, everything || shares(.scriptKeys))
    }

    /// Replaces what everyone may read. Nil asks about everything again.
    public func share(reading what: Grant.Shared?) {
        change { grants in
            grants.removeAll { $0.shared == .everything || $0.shared == .scriptKeys }
            if let what { grants.insert(.shared(what), at: 0) }
        }
    }

    public func add(_ grant: Grant) {
        guard !grant.program.isEmpty else { return }
        change { grants in
            // a grant for everything replaces the single ones
            grants.removeAll { $0.id == grant.id || (grant.entry == nil && $0.agent == grant.agent && $0.program == grant.program) }
            grants.insert(grant, at: 0)
        }
    }

    public func revoke(_ id: String) {
        change { $0.removeAll { $0.id == id } }
    }

    public func revokeAll() {
        change { $0 = [] }
    }

    /// Call once the vault is open. A file that was not sealed by it is ignored.
    public func load() {
        guardGrants.lock()
        defer { guardGrants.unlock() }
        read = true
        if unsaved { return save() }
        grants = []
        guard let file, let data = try? Data(contentsOf: file),
              let sealed = try? JSONDecoder().decode(Sealed.self, from: data),
              let mac = try? seal(sealed.payload), mac == sealed.mac else { return }
        grants = (try? JSONDecoder().decode([Grant].self, from: sealed.payload)) ?? []
    }

    private func change(_ edit: (inout [Grant]) -> Void) {
        guardGrants.lock()
        defer { guardGrants.unlock() }
        edit(&grants)
        save()
    }

    private func save() {
        guard let file else { return }
        unsaved = false
        if grants.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        guard let payload = try? JSONEncoder().encode(grants) else { return }
        // locked: written unsealed, so quitting now drops the grants rather than keeping revoked ones
        let mac = try? seal(payload)
        unsaved = mac == nil
        guard let data = try? JSONEncoder().encode(Sealed(payload: payload, mac: mac ?? "")) else { return }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
