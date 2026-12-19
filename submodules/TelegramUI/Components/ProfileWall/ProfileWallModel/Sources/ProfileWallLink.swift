import Foundation

/// A profile's Wall is a public Telegram group named in its owner's bio by one line "Wall: t.me/<address>" (Soneta for
/// Android 1.3's `ProfileWallLink`, ported rule for rule: both apps must read and write the same bios).
///
/// The marker starts a line, or follows the end of a sentence on it ("Developer. Wall: t.me/x"); the link is a plain
/// public username, nothing after it on the line. Lengths and offsets are UTF-16 units, as Android counts them and as
/// the server limits a bio.
public enum ProfileWallLink {
    private static let link: NSRegularExpression = {
        return try! NSRegularExpression(
            pattern: #"(?:^|[.!?][ \t]+)[ \t]*wall:[ \t]*(?:https?://)?t\.me/([a-z][a-z0-9_]{0,31})/?[ \t]*$"#,
            options: [.caseInsensitive, .anchorsMatchLines]
        )
    }()

    private static let address: NSRegularExpression = {
        return try! NSRegularExpression(pattern: #"^[A-Za-z][A-Za-z0-9_]{3,30}[A-Za-z0-9]$"#, options: [])
    }()

    private static func firstMatch(_ text: NSString) -> NSTextCheckingResult? {
        return ProfileWallLink.link.firstMatch(in: text as String, options: [], range: NSRange(location: 0, length: text.length))
    }

    public static func hasLink(_ about: String?) -> Bool {
        guard let about else {
            return false
        }
        return ProfileWallLink.firstMatch(about as NSString) != nil
    }

    /// The address of the bio's Wall, lowercased; nil when the bio names none, or more than one.
    public static func parse(_ about: String?) -> String? {
        guard let about else {
            return nil
        }
        let text = about as NSString
        let matches = ProfileWallLink.link.matches(in: about, options: [], range: NSRange(location: 0, length: text.length))
        guard matches.count == 1 else {
            return nil
        }
        return text.substring(with: matches[0].range(at: 1)).lowercased()
    }

    /// Whether a new group may take this public address (5 to 32 characters, a letter first, no underscore last).
    public static func validAddress(_ username: String?) -> Bool {
        guard let username else {
            return false
        }
        let text = username as NSString
        return ProfileWallLink.address.firstMatch(in: username, options: [], range: NSRange(location: 0, length: text.length)) != nil
    }

    /// The bio with "Wall: t.me/<username>" on a line of its own after it, nil when the address is not valid, the bio
    /// already names a Wall, or the result would not fit in `limit`. The bio itself is never shortened.
    public static func append(_ about: String?, username: String, limit: Int) -> String? {
        if !ProfileWallLink.validAddress(username) || ProfileWallLink.hasLink(about) {
            return nil
        }
        var prefix = ""
        if let about, !about.isEmpty {
            prefix = about + ((about as NSString).hasSuffix("\n") ? "" : "\n")
        }
        let result = prefix + "Wall: t.me/" + username
        return (result as NSString).length <= limit ? result : nil
    }

    /// The bio without its Wall links, nil when it has none. Only "Wall: t.me/…" goes: the sentence before it on the
    /// same line stays, and a line left empty is removed.
    public static func remove(_ about: String?) -> String? {
        guard let about, ProfileWallLink.hasLink(about) else {
            return nil
        }
        var result = about as NSString
        while let match = ProfileWallLink.firstMatch(result) {
            let matched = result.substring(with: match.range) as NSString
            let markerOffset = matched.range(of: "wall:", options: .caseInsensitive).location
            let start = match.range.location + markerOffset
            var before = trimmingTrailingBlanks(result.substring(to: start)) as NSString
            var after = result.substring(from: match.range.location + match.range.length) as NSString
            if before.length == 0 || before.hasSuffix("\n") {
                if after.hasPrefix("\n") {
                    after = after.substring(from: 1) as NSString
                } else if before.hasSuffix("\n") {
                    before = before.substring(to: before.length - 1) as NSString
                }
            }
            result = ((before as String) + (after as String)) as NSString
        }
        return javaTrim(result as String)
    }

    /// The address a new Wall group is offered: the user's own username with "_wall", or "wall" and six digits.
    public static func suggestedAddress(publicUsername: String?, randomSixDigits: () -> Int = { Int.random(in: 100000 ... 999999) }) -> String {
        guard let publicUsername, !publicUsername.isEmpty else {
            return "wall\(randomSixDigits())"
        }
        let text = publicUsername as NSString
        return text.substring(to: min(27, text.length)) + "_wall"
    }

    private static func trimmingTrailingBlanks(_ text: String) -> String {
        let units = Array(text.utf16)
        var end = units.count
        while end > 0, units[end - 1] == 0x20 || units[end - 1] == 0x09 {
            end -= 1
        }
        return String(utf16CodeUnits: units, count: end)
    }

    /// `String.trim()` in Java: drops every UTF-16 unit up to U+0020 at both ends.
    private static func javaTrim(_ text: String) -> String {
        let units = Array(text.utf16)
        var start = 0
        var end = units.count
        while start < end, units[start] <= 0x20 {
            start += 1
        }
        while end > start, units[end - 1] <= 0x20 {
            end -= 1
        }
        return String(utf16CodeUnits: Array(units[start ..< end]), count: end - start)
    }
}
