import Foundation

/// An entry without any secret in it.
public struct VaultItem: Codable, Equatable, Identifiable {
    public var uuid: String
    public var title: String
    public var login: String
    public var category: String
    public var template: String
    public var icon: String
    public var favorite: Bool
    public var trashed: Bool
    /// When anything in the entry last changed.
    public var revision: Int64
    public var createdAt: Int64
    public var usageCount: Int64
    public var lastUsed: Int64
    public var urls: [String]
    public var folders: [String]
    public var hasPassword: Bool
    public var hasTOTP: Bool
    public var hasPasskey: Bool
    public var reused: Bool
    /// Note, folder names and non-secret fields, only for searching.
    public var keywords: String
    /// The script keys in it, each asked for as `title/label`, when it is a key set. The helper decides which are.
    public var keyFields: [KeyField]?

    public var id: String { uuid }

    enum CodingKeys: String, CodingKey {
        case uuid, title, login, category, template, icon, favorite, trashed, revision, urls, folders, reused, keywords
        case createdAt = "created_at"
        case usageCount = "usage_count"
        case lastUsed = "last_used"
        case hasPassword = "has_password"
        case hasTOTP = "has_totp"
        case hasPasskey = "has_passkey"
        case keyFields = "key_fields"
    }

    public init(uuid: String, title: String, login: String, category: String = "login", urls: [String] = [],
                usageCount: Int64 = 0, lastUsed: Int64 = 0, favorite: Bool = false, trashed: Bool = false,
                folders: [String] = [], hasPassword: Bool = true, hasTOTP: Bool = false, hasPasskey: Bool = false) {
        self.uuid = uuid
        self.title = title
        self.login = login
        self.category = category
        self.template = category + ".default"
        self.icon = ""
        self.favorite = favorite
        self.trashed = trashed
        self.revision = 0
        self.createdAt = 0
        self.usageCount = usageCount
        self.lastUsed = lastUsed
        self.urls = urls
        self.folders = folders
        self.hasPassword = hasPassword
        self.hasTOTP = hasTOTP
        self.hasPasskey = hasPasskey
        self.reused = false
        self.keywords = ""
    }
}

extension VaultItem {
    /// Other entries that are likely for the same account, such as a passkey saved apart from its password.
    public func partners(in items: [VaultItem]) -> [VaultItem] {
        func sites(_ item: VaultItem) -> Set<String> { Set(item.urls.compactMap(Matching.host).map(Matching.registrableDomain)) }
        let own = sites(self)
        let found = items.filter {
            $0.uuid != uuid && !$0.trashed
                && (!own.isDisjoint(with: sites($0)) || $0.title.caseInsensitiveCompare(title) == .orderedSame)
        }
        // the same account first; what one has and the other lacks is the reason to merge
        func fits(_ item: VaultItem) -> Int {
            (!login.isEmpty && item.login.caseInsensitiveCompare(login) == .orderedSame ? 2 : 0)
                + (item.hasPasskey != hasPasskey || item.hasPassword != hasPassword ? 1 : 0)
        }
        return found.sorted { (fits($1), $0.title) < (fits($0), $1.title) }
    }

    /// Which of two entries better stays when they are merged.
    public static func staying(_ one: VaultItem, _ other: VaultItem) -> (VaultItem, VaultItem) {
        func weight(_ item: VaultItem) -> (Int, Int64) { (item.hasPassword ? 1 : 0, item.usageCount) }
        return weight(one) >= weight(other) ? (one, other) : (other, one)
    }
}

/// A field of a key set.
public struct KeyField: Codable, Equatable {
    public var uid: Int64
    public var label: String

    public init(uid: Int64, label: String) {
        self.uid = uid
        self.label = label
    }
}

/// Entries titled `title/label` to become one entry.
public struct KeySet: Codable, Equatable {
    public var title: String
    public var uuids: [String]
    public var picture: Data?
}

public struct ItemField: Codable, Equatable, Identifiable {
    public var uid: Int64
    public var type: String
    public var label: String
    /// Empty for secrets, which are fetched one at a time.
    public var value: String
    public var secret: Bool
    public var hasValue: Bool
    public var order: Int64
    public var historyCount: Int

    public var id: Int64 { uid }

    enum CodingKeys: String, CodingKey {
        case uid, type, label, value, secret, order
        case hasValue = "has_value"
        case historyCount = "history_count"
    }
}

/// A passkey in an entry, as shown.
public struct Passkey: Codable, Equatable {
    /// Empty when it cannot be removed here.
    public var uuid: String
    public var site: String
    public var user: String
    public var createdAt: Int64
    public var lastUsed: Int64

    enum CodingKeys: String, CodingKey {
        case uuid, site, user
        case createdAt = "created_at"
        case lastUsed = "last_used"
    }
}

public struct ItemDetail: Decodable, Equatable {
    public var item: VaultItem
    public var note: String
    public var fields: [ItemField]
    public var passkeys: [Passkey]

    enum CodingKeys: String, CodingKey { case note, fields, passkeys }

    public init(from decoder: Decoder) throws {
        item = try VaultItem(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        note = try values.decode(String.self, forKey: .note)
        fields = try values.decode([ItemField].self, forKey: .fields)
        passkeys = try values.decode([Passkey].self, forKey: .passkeys)
    }
}

public struct OneTimeCode: Codable, Equatable {
    public var code: String
    public var remaining: Int
    public var period: Int
}

public struct OldValue: Codable, Equatable {
    public var updatedAt: Int64
    public var value: String

    enum CodingKeys: String, CodingKey {
        case value
        case updatedAt = "updated_at"
    }
}

public struct VaultFolder: Codable, Equatable, Identifiable, Hashable {
    public var uuid: String
    public var title: String
    public var id: String { uuid }
}

public struct FieldEdit: Codable, Equatable {
    public var uid: Int64
    public var type: String
    public var label: String
    /// nil keeps the stored value.
    public var value: String?
    public var secret: Bool
    public var deleted: Bool

    public init(uid: Int64, type: String, label: String = "", value: String? = nil, secret: Bool = false, deleted: Bool = false) {
        self.uid = uid
        self.type = type
        self.label = label
        self.value = value
        self.secret = secret
        self.deleted = deleted
    }
}

public struct ItemEdit: Codable, Equatable {
    public var uuid: String
    public var revision: Int64
    public var title: String
    public var note: String
    public var category: String
    public var template: String
    public var icon: String
    public var favorite: Bool
    public var fields: [FieldEdit]
    public var folders: [String]?
    /// A PNG or JPEG for the entry alone, in place of `icon`.
    public var picture: Data?

    public init(uuid: String = "", revision: Int64 = 0, title: String, note: String = "", category: String = "login",
                template: String = "", icon: String = "", favorite: Bool = false, fields: [FieldEdit] = [], folders: [String]? = nil) {
        self.uuid = uuid
        self.revision = revision
        self.title = title
        self.note = note
        self.category = category
        self.template = template
        self.icon = icon
        self.favorite = favorite
        self.fields = fields
        self.folders = folders
    }
}

/// One change for several entries. What is nil stays as it is.
public struct BulkEdit: Encodable, Equatable {
    public var uuids: [String]
    public var trashed: Bool?
    public var favorite: Bool?
    /// A folder to put them in, besides those they are in.
    public var addFolder: String?

    enum CodingKeys: String, CodingKey {
        case uuids, trashed, favorite, addFolder = "add_folder"
    }

    public init(uuids: [String], trashed: Bool? = nil, favorite: Bool? = nil, addFolder: String? = nil) {
        self.uuids = uuids
        self.trashed = trashed
        self.favorite = favorite
        self.addFolder = addFolder
    }
}
