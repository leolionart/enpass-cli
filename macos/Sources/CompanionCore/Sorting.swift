import Foundation

public enum ItemSort: String, CaseIterable {
    case name, modified, created, lastUsed, mostUsed

    public var label: String {
        switch self {
        case .name: return "Tên"
        case .modified: return "Ngày sửa"
        case .created: return "Ngày tạo"
        case .lastUsed: return "Dùng gần đây"
        case .mostUsed: return "Dùng nhiều nhất"
        }
    }

    /// Names run A to Z, everything else newest or most first; `reversed` flips that.
    /// Entries that tie go newest first: one change to many entries, such as new pictures, gives all of them the same date.
    public func sorted(_ items: [VaultItem], reversed: Bool = false) -> [VaultItem] {
        let vietnamese = Locale(identifier: "vi_VN")
        func byName(_ a: VaultItem, _ b: VaultItem) -> Bool {
            let order = a.title.compare(b.title, options: [.caseInsensitive, .numeric], range: nil, locale: vietnamese)
            return order == .orderedSame ? a.uuid < b.uuid : order == .orderedAscending
        }
        func key(_ item: VaultItem) -> Int64 {
            switch self {
            case .name: return 0
            case .modified: return item.revision
            case .created: return item.createdAt
            // making an entry counts as using it, or a new one would be last
            case .lastUsed: return max(item.lastUsed, item.createdAt)
            case .mostUsed: return item.usageCount
            }
        }
        let result = items.sorted { a, b in
            if key(a) != key(b) { return key(a) > key(b) }
            if self != .name, a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            return byName(a, b)
        }
        return reversed ? result.reversed() : result
    }
}

/// Fills and copies made in this app. Kept beside the app, so using a password never writes to the vault.
public final class UsageLog {
    private struct Entry: Codable {
        var count: Int64
        var last: Int64
    }

    private let file: URL
    private var entries: [String: Entry]

    public init(directory: URL) {
        file = directory.appendingPathComponent("usage.json")
        entries = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: file))) ?? [:]
    }

    public func record(_ uuid: String, at date: Date = Date()) {
        entries[uuid] = Entry(count: (entries[uuid]?.count ?? 0) + 1, last: Int64(date.timeIntervalSince1970))
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Adds what happened here to what the vault already counts.
    public func apply(to items: [VaultItem]) -> [VaultItem] {
        items.map { item in
            guard let entry = entries[item.uuid] else { return item }
            var used = item
            used.usageCount += entry.count
            used.lastUsed = max(used.lastUsed, entry.last)
            return used
        }
    }
}
