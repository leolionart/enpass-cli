import Darwin
import Foundation
import Security

public struct ProcessFacts: Equatable {
    public var path: String
    public var args: [String]

    public init(path: String, args: [String] = []) {
        self.path = path
        self.args = args
    }
}

/// Who is asking, worked out from the processes that led to the request. It is a label
/// for the user to read: any program can name itself after an agent, so nothing trusts it.
public struct AgentIdentity: Equatable {
    public var name: String
    /// The app the agent runs inside, such as a terminal or a daemon.
    public var via: String
    /// Working directory of the agent, which tells two sessions of one agent apart.
    public var project: String
    public var session: String

    public init(name: String = "Không rõ", via: String = "", project: String = "", session: String = "") {
        self.name = name
        self.via = via
        self.project = project
        self.session = session
    }

    private static let agents = [
        "claude": "Claude Code", "codex": "Codex", "omp": "OMP", "opencode": "OpenCode", "gemini": "Gemini CLI",
        "agy": "Antigravity", "cursor-agent": "Cursor", "droid": "Droid", "amp": "Amp", "aider": "Aider",
    ]
    static func isInterpreter(_ name: String) -> Bool {
        ["node", "bun", "deno", "python", "ruby", "perl", "tsx"].contains { name == $0 || name.hasPrefix($0 + "3") || name.hasPrefix($0 + "2") }
    }
    private static let passThrough: Set<String> = [
        "zsh", "bash", "sh", "fish", "-zsh", "-bash", "env", "login", "sudo", "xargs", "timeout", "make", "launchd", "tmux",
    ]

    static func bare(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent.lowercased()
        for suffix in [".js", ".mjs", ".cjs", ".ts", ".py", ".sh"] where name.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    /// The program's own names: executable, argv[0], and the script an interpreter runs.
    private static func names(of process: ProcessFacts) -> [String] {
        var names = [bare(process.path)]
        if let first = process.args.first { names.append(bare(first)) }
        if names.contains(where: isInterpreter), process.args.count > 1 { names.append(bare(process.args[1])) }
        // Claude Code's executable is named after its version
        if process.path.contains("/claude/versions/") { names.append("claude") }
        return names
    }

    private static func host(of process: ProcessFacts) -> String? {
        let title = (process.args.first ?? "").lowercased()
        if title.hasPrefix("clisbot") || process.path.contains("/Clisbot.app/") { return "Clisbot" }
        if process.path.contains("/Visual Studio Code.app/") { return "VS Code" }
        let apps = ["terminal": "Terminal", "iterm2": "iTerm", "ghostty": "Ghostty", "warp": "Warp", "cron": "cron", "sshd": "SSH"]
        return apps[bare(process.path)]
    }

    /// `chain` starts with the requesting process itself and goes outwards.
    /// Returns the identity and the position of the process it was named after.
    public static func identify(_ chain: [ProcessFacts]) -> (identity: AgentIdentity, index: Int?) {
        let parents = Array(chain.enumerated().dropFirst())
        let via = parents.lazy.compactMap { host(of: $0.element) }.first ?? ""
        for (index, process) in parents {
            if let label = names(of: process).lazy.compactMap({ agents[$0] }).first {
                return (AgentIdentity(name: label, via: via), index)
            }
        }
        for (index, process) in parents where host(of: process) == nil {
            let program = bare(process.path)
            if passThrough.contains(program) || passThrough.contains(bare(process.args.first ?? "")) { continue }
            let script = isInterpreter(program) && process.args.count > 1 && !process.args[1].hasPrefix("-")
            return (AgentIdentity(name: script ? (process.args[1] as NSString).lastPathComponent : program, via: via), index)
        }
        return (AgentIdentity(name: "Shell", via: via), nil)
    }
}

/// What macOS says about a running process of this user.
enum Processes {
    static func path(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : "pid \(pid)"
    }

    static func parent(_ pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    /// Arguments, and only the named environment variables: the rest may hold secrets.
    static func arguments(_ pid: pid_t, environment wanted: [String] = []) -> (args: [String], environment: [String: String]) {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return ([], [:]) }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return ([], [:]) }
        let count = buffer.withUnsafeBytes { Int($0.load(as: Int32.self)) }
        var position = 4
        func next() -> String? {
            guard position < size else { return nil }
            let end = buffer[position..<size].firstIndex(of: 0) ?? size
            defer { position = end + 1 }
            return String(decoding: buffer[position..<end], as: UTF8.self)
        }
        _ = next() // executable path, padded with zeros
        while position < size, buffer[position] == 0 { position += 1 }
        var args: [String] = []
        while args.count < count, let argument = next() { args.append(argument) }
        var environment: [String: String] = [:]
        while !wanted.isEmpty, let entry = next(), !entry.isEmpty {
            guard let equals = entry.firstIndex(of: "=") else { continue }
            let name = String(entry[..<equals])
            if wanted.contains(name) { environment[name] = String(entry[entry.index(after: equals)...]) }
        }
        return (args, environment)
    }

    static func directory(_ pid: pid_t) -> String {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return "" }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// Something that stays the same across updates of the agent and differs for impostors:
    /// the signer of a native program, or the script an interpreter runs.
    static func program(_ pid: pid_t, _ facts: ProcessFacts, directory: String) -> String {
        let names = [AgentIdentity.bare(facts.path), AgentIdentity.bare(facts.args.first ?? "")]
        if names.contains(where: AgentIdentity.isInterpreter) {
            // a shared interpreter must never stand for all of its scripts
            guard facts.args.count > 1, !facts.args[1].hasPrefix("-") else { return "" }
            let script = URL(fileURLWithPath: facts.args[1], relativeTo: URL(fileURLWithPath: directory, isDirectory: true))
            return "script:" + script.standardizedFileURL.resolvingSymlinksInPath().path
        }
        return signer(pid) ?? "path:" + facts.path
    }

    private static func signer(_ pid: pid_t) -> String? {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }
        var file: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
              SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let values = information as? [String: Any],
              let team = values[kSecCodeInfoTeamIdentifier as String] as? String,
              let identifier = values[kSecCodeInfoIdentifier as String] as? String else { return nil }
        return "team:\(team):\(identifier)"
    }
}
