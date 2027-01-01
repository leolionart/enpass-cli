import Foundation

/// The short command agents run, a link to the helper inside the app.
public struct AgentCommand {
    public static let name = "enpass-agent"

    public enum State: Equatable {
        /// Ready to use at this path.
        case installed(String)
        /// Could be linked here.
        case missing(String)
        /// Another program has the name, or no folder on the usual path can be written to.
        case unavailable
    }

    private let helper: String
    private let folders: [String]

    public init(helper: String, folders: [String] = ["/opt/homebrew/bin", "/usr/local/bin"]) {
        self.helper = helper
        self.folders = folders
    }

    public var state: State {
        let files = FileManager.default
        var free: String?
        for folder in folders {
            let link = folder + "/" + Self.name
            if let target = try? files.destinationOfSymbolicLink(atPath: link) {
                if target == helper { return .installed(link) }
                // left behind by an app that was moved or removed
                if !files.fileExists(atPath: link), free == nil, files.isWritableFile(atPath: folder) { free = link }
            } else if !files.fileExists(atPath: link), free == nil, files.isWritableFile(atPath: folder) {
                free = link
            }
        }
        return free.map(State.missing) ?? .unavailable
    }

    /// `enpass-cli` next to an `enpass-agent` of ours, so that the command line is updated with the app.
    /// An `enpass-cli` installed some other way is left alone.
    public func linkCommandLine() {
        guard case .installed(let link) = state else { return }
        let cli = (link as NSString).deletingLastPathComponent + "/enpass-cli"
        guard !FileManager.default.fileExists(atPath: cli), (try? FileManager.default.destinationOfSymbolicLink(atPath: cli)) == nil else { return }
        try? FileManager.default.createSymbolicLink(atPath: cli, withDestinationPath: helper)
    }

    public func install() throws {
        guard case .missing(let link) = state else { return }
        // only ever a dead link of the same name, see `state`
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) != nil { try FileManager.default.removeItem(atPath: link) }
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: helper)
    }
}
