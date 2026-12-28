import Foundation

/// What someone sees who opens the app for the first time.
public enum WelcomeStep: Int, CaseIterable {
    /// Whether they use Enpass already.
    case hello
    /// Install Enpass and make a vault there. This app never makes one: Enpass has not published the format.
    case create
    /// The vault is there; macOS has to let the app read it.
    case access
    case unlock
    /// The vault is open: what else there is to set up.
    case extras

    /// - Parameters:
    ///   - answered: said whether they use Enpass
    ///   - found: the files of a vault exist, which can be seen without permission to read them
    ///   - readable: the vault has been read
    public static func current(answered: Bool, found: Bool, readable: Bool, unlocked: Bool) -> WelcomeStep {
        if unlocked { return .extras }
        if found && readable { return .unlock }
        if !answered { return .hello }
        return found ? .access : .create
    }
}

/// The Enpass app itself.
public enum EnpassApp {
    public static let identifier = "in.sinew.Enpass-Desktop"
    /// Its Mac App Store page. That version keeps its vault where `VaultLocation` looks first.
    public static let store = URL(string: "https://apps.apple.com/app/id732710998")!
}
