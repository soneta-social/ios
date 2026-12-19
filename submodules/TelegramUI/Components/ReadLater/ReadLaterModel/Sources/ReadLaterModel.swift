import Foundation

/// A style of a saved message's text, kept so the reader shows it as the message did. Telegram's entities count in
/// UTF-16 units, and so do `start` and `length`.
public struct ReadLaterRange: Codable, Equatable {
    public enum Style: String, Codable {
        case bold
        case italic
        case underline
        case strike
        case quote
        case spoiler
        case code
    }

    public var style: Style
    public var start: Int
    public var length: Int

    public init(style: Style, start: Int, length: Int) {
        self.style = style
        self.start = start
        self.length = length
    }
}

/// A message saved for later on this device (Soneta for Android's `ReadLaterEntry`): its text, styles and source, read
/// or not, and where the reader left off.
public struct ReadLaterEntry: Codable, Equatable {
    /// The chat's id (`EnginePeer.Id.toInt64()`) and the message's namespace and id in it.
    public var peerId: Int64
    public var messageNamespace: Int32
    public var messageId: Int32
    /// When it was saved, in seconds since 1970.
    public var savedAt: Double
    /// The chat's title when the message was saved.
    public var title: String
    public var text: String
    public var isRead: Bool
    /// The first character of the line the reader showed on top, in UTF-16 units.
    public var position: Int
    public var ranges: [ReadLaterRange]

    /// Clamps `position` into the text and drops styles that do not lie within it.
    public init(peerId: Int64, messageNamespace: Int32, messageId: Int32, savedAt: Double, title: String, text: String, isRead: Bool, position: Int = 0, ranges: [ReadLaterRange] = []) {
        let length = (text as NSString).length
        self.peerId = peerId
        self.messageNamespace = messageNamespace
        self.messageId = messageId
        self.savedAt = savedAt
        self.title = title
        self.text = text
        self.isRead = isRead
        self.position = min(length, max(0, position))
        self.ranges = ranges.filter { range in
            return range.start >= 0 && range.length > 0 && range.start <= length - range.length
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let ranges = (try? container.decode([LossyRange].self, forKey: .ranges))?.compactMap(\.value) ?? []
        self.init(
            peerId: try container.decode(Int64.self, forKey: .peerId),
            messageNamespace: try container.decode(Int32.self, forKey: .messageNamespace),
            messageId: try container.decode(Int32.self, forKey: .messageId),
            savedAt: try container.decode(Double.self, forKey: .savedAt),
            title: try container.decode(String.self, forKey: .title),
            text: try container.decode(String.self, forKey: .text),
            isRead: try container.decode(Bool.self, forKey: .isRead),
            position: (try? container.decode(Int.self, forKey: .position)) ?? 0,
            ranges: ranges
        )
    }

    /// A style a later version may add is skipped, not the whole entry.
    private struct LossyRange: Decodable {
        let value: ReadLaterRange?

        init(from decoder: Decoder) throws {
            self.value = try? ReadLaterRange(from: decoder)
        }
    }

    public var key: Key {
        return Key(peerId: self.peerId, messageNamespace: self.messageNamespace, messageId: self.messageId)
    }

    public struct Key: Hashable {
        public var peerId: Int64
        public var messageNamespace: Int32
        public var messageId: Int32

        public init(peerId: Int64, messageNamespace: Int32, messageId: Int32) {
            self.peerId = peerId
            self.messageNamespace = messageNamespace
            self.messageId = messageId
        }
    }

    /// The text with every non-blank character under a spoiler as "●", so a list's preview and the reader keep it
    /// hidden. A UTF-16 unit is replaced by one: the length stays, and the styles' ranges with it.
    public var maskedText: String {
        let spoilers = self.ranges.filter { $0.style == .spoiler }
        if spoilers.isEmpty {
            return self.text
        }
        var units = Array(self.text.utf16)
        let mask = "●".utf16.first!
        for range in spoilers {
            for index in range.start ..< range.start + range.length {
                let unit = units[index]
                if let scalar = Unicode.Scalar(unit), scalar.properties.isWhitespace {
                    continue
                }
                units[index] = mask
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    public var hasSpoilers: Bool {
        return self.ranges.contains(where: { $0.style == .spoiler })
    }
}

/// Everything Read Later keeps for an account: the saved messages and the reader's text size.
public struct ReadLaterState: Codable, Equatable {
    public static let defaultFontSize = 18
    public static let fontSizes = 14 ... 30

    public var entries: [ReadLaterEntry]
    public var fontSize: Int

    public init(entries: [ReadLaterEntry] = [], fontSize: Int = ReadLaterState.defaultFontSize) {
        self.entries = entries
        self.fontSize = min(ReadLaterState.fontSizes.upperBound, max(ReadLaterState.fontSizes.lowerBound, fontSize))
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(entries: (try? container.decode([ReadLaterEntry].self, forKey: .entries)) ?? [], fontSize: (try? container.decode(Int.self, forKey: .fontSize)) ?? ReadLaterState.defaultFontSize)
    }

    public func entry(_ key: ReadLaterEntry.Key) -> ReadLaterEntry? {
        return self.entries.first(where: { $0.key == key })
    }

    public func contains(_ key: ReadLaterEntry.Key) -> Bool {
        return self.entry(key) != nil
    }

    /// Saves the entry, or replaces the one saved for its message.
    public mutating func store(_ entry: ReadLaterEntry) {
        if let index = self.entries.firstIndex(where: { $0.key == entry.key }) {
            self.entries[index] = entry
        } else {
            self.entries.append(entry)
        }
    }

    public mutating func remove(_ key: ReadLaterEntry.Key) {
        self.entries.removeAll(where: { $0.key == key })
    }

    public mutating func setRead(_ key: ReadLaterEntry.Key, _ isRead: Bool) {
        if let index = self.entries.firstIndex(where: { $0.key == key }) {
            self.entries[index].isRead = isRead
        }
    }

    /// The reader's place, kept only for the entry it was opened on: a message removed and saved again meanwhile is a
    /// new entry, which starts at its top.
    public mutating func setPosition(_ key: ReadLaterEntry.Key, savedAt: Double, position: Int) {
        if let index = self.entries.firstIndex(where: { $0.key == key && $0.savedAt == savedAt }) {
            let entry = self.entries[index]
            self.entries[index] = ReadLaterEntry(peerId: entry.peerId, messageNamespace: entry.messageNamespace, messageId: entry.messageId, savedAt: entry.savedAt, title: entry.title, text: entry.text, isRead: entry.isRead, position: position, ranges: entry.ranges)
        }
    }

    /// The list's sections: unread, then read, each the latest saved first.
    public var sections: (unread: [ReadLaterEntry], read: [ReadLaterEntry]) {
        let sorted = self.entries.sorted(by: { lhs, rhs in
            if lhs.savedAt != rhs.savedAt {
                return lhs.savedAt > rhs.savedAt
            }
            return lhs.messageId > rhs.messageId
        })
        return (sorted.filter { !$0.isRead }, sorted.filter { $0.isRead })
    }
}
