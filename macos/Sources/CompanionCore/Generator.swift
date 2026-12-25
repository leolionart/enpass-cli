import Foundation

public enum PasswordGenerator {
    /// Uses the system's cryptographically secure generator and includes every chosen class.
    public static func make(length: Int, digits: Bool = true, symbols: Bool = true) -> String {
        // characters that are easy to confuse (l, I, O, 0, 1) are left out
        var classes = ["abcdefghijkmnopqrstuvwxyz", "ABCDEFGHJKLMNPQRSTUVWXYZ"]
        if digits { classes.append("23456789") }
        if symbols { classes.append("!@#$%^&*-_=+?.") }
        let pool = classes.joined()
        let size = max(length, classes.count)
        var characters = classes.map { $0.randomElement()! }
        while characters.count < size { characters.append(pool.randomElement()!) }
        return String(characters.shuffled())
    }
}
