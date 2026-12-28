import Foundation

public enum AccessOutcome: String, Codable {
    case approved, reused, denied, noMatch, failed, locked, blocked

    public var gaveValue: Bool { self == .approved || self == .reused }

    public var label: String {
        switch self {
        case .approved: return "Bạn cho phép"
        case .reused: return "Theo quyền đã cấp"
        case .denied: return "Bạn từ chối"
        case .noMatch: return "Không khớp mục"
        case .failed: return "Không thực hiện được"
        case .locked: return "Vault đang khóa"
        case .blocked: return "Đang chặn mọi agent"
        }
    }
}

/// One request from a script or agent. Never holds the value that was asked for.
public struct AccessRecord: Codable, Equatable, Identifiable {
    public var id: UUID
    public var time: Date
    public var agent: String
    public var via: String
    public var project: String
    public var session: String
    public var title: String
    public var field: String
    public var outcome: AccessOutcome
    public var detail: String
    public var chain: [String]

    public init(time: Date, identity: AgentIdentity, title: String, field: String, outcome: AccessOutcome,
                detail: String = "", chain: [String] = []) {
        id = UUID()
        self.time = time
        agent = identity.name
        via = identity.via
        project = identity.project
        session = identity.session
        self.title = title
        self.field = field
        self.outcome = outcome
        self.detail = detail
        self.chain = chain
    }
}

/// Everything one agent asked for in one project.
public struct AgentSummary: Equatable, Identifiable {
    public var agent: String
    public var via: String
    public var project: String
    public var total: Int
    public var allowed: Int
    public var last: Date
    /// Entries it was actually given, most recent first.
    public var titles: [String]

    public var id: String { [agent, via, project].joined(separator: "\u{0}") }
}

/// Kept on disk beside the app so the statistics survive a restart.
public final class AccessLog {
    private let file: URL
    private let limit: Int
    /// Newest first.
    public private(set) var records: [AccessRecord]

    public init(directory: URL, limit: Int = 2000) {
        file = directory.appendingPathComponent("access.json")
        self.limit = limit
        records = (try? JSONDecoder().decode([AccessRecord].self, from: Data(contentsOf: file))) ?? []
    }

    public func add(_ record: AccessRecord) {
        records = Array(([record] + records).prefix(limit))
        save()
    }

    public func clear() {
        records = []
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    public static func summarize(_ records: [AccessRecord]) -> [AgentSummary] {
        var found: [String: AgentSummary] = [:]
        for record in records.sorted(by: { $0.time > $1.time }) {
            let key = [record.agent, record.via, record.project].joined(separator: "\u{0}")
            var summary = found[key] ?? AgentSummary(agent: record.agent, via: record.via, project: record.project,
                                                     total: 0, allowed: 0, last: record.time, titles: [])
            summary.total += 1
            if record.outcome.gaveValue {
                summary.allowed += 1
                if !summary.titles.contains(record.title) { summary.titles.append(record.title) }
            }
            found[key] = summary
        }
        return found.values.sorted { $0.last > $1.last }
    }
}
