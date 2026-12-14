import Foundation

/// The list of public MTProto proxies that `ProxyFallbackController` falls back to.
///
/// The list is plain text: one `tg://proxy?server=…&port=…&secret=…` link per line, best first; blank lines and lines
/// starting with `#` are skipped. `scripts/proxy-list/collect.py` writes it (the same list and format as Soneta for
/// Android). Only MTProto proxies with a hexadecimal secret and an IPv4 or host name address are kept: the list comes
/// from the network, so anything else is dropped instead of being handed to the connection.
///
/// Foundation only, so that it runs in host tests.
public enum ProxyFallbackList {
    /// More than collect.py ever writes; a longer list is cut here.
    public static let maxEntries = 500

    public struct Entry: Hashable, CustomStringConvertible {
        /// Lowercase host name or IPv4 address.
        public let host: String
        public let port: Int32
        /// Lowercase hex: 16 bytes, `dd` and 16 bytes, or `ee`, 16 bytes and the fake TLS domain.
        public let secret: String

        public init(host: String, port: Int32, secret: String) {
            self.host = host.lowercased()
            self.port = port
            self.secret = secret.lowercased()
        }

        /// The canonical link, as the list writes it.
        public var link: String {
            return "tg://proxy?server=\(self.host)&port=\(self.port)&secret=\(self.secret)"
        }

        /// The secret's bytes, as MtProtoKit stores an MTProto proxy's secret (`MTProxySecret.serialize()`).
        public var secretData: Data {
            return dataFromHex(self.secret) ?? Data()
        }

        public var description: String {
            return self.link
        }
    }

    /// Parses a list, keeping its order and dropping duplicates and anything invalid.
    public static func parse(_ text: String?) -> [Entry] {
        guard let text else {
            return []
        }
        var result: [Entry] = []
        var seen = Set<Entry>()
        for line in text.split(omittingEmptySubsequences: true, whereSeparator: { $0.isNewline }) {
            if result.count >= self.maxEntries {
                break
            }
            if let entry = self.parseLink(line.trimmingCharacters(in: .whitespaces)), seen.insert(entry).inserted {
                result.append(entry)
            }
        }
        return result
    }

    /// Parses one `tg://proxy` or `https://t.me/proxy` link, or returns nil.
    public static func parseLink(_ link: String) -> Entry? {
        if link.isEmpty || link.hasPrefix("#") {
            return nil
        }
        let lower = link.lowercased()
        guard lower.hasPrefix("tg://proxy?") || lower.hasPrefix("https://t.me/proxy?"), let queryStart = link.firstIndex(of: "?") else {
            return nil
        }
        var host: String?
        var port: Int32?
        var secret: String?
        for pair in link[link.index(after: queryStart)...].split(separator: "&", omittingEmptySubsequences: true) {
            guard let equals = pair.firstIndex(of: "="), equals != pair.startIndex else {
                continue
            }
            let key = String(pair[pair.startIndex ..< equals])
            guard let value = String(pair[pair.index(after: equals)...]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding else {
                return nil
            }
            switch key {
            case "server":
                host = value.lowercased()
            case "port":
                guard let value = Int32(value) else {
                    return nil
                }
                port = value
            case "secret":
                secret = value.lowercased()
            default:
                break
            }
        }
        guard let host, self.isValidHost(host), let port, port > 0, port <= 65535, let secret, self.isValidSecret(secret) else {
            return nil
        }
        return Entry(host: host, port: port, secret: secret)
    }

    public static func isValidHost(_ host: String) -> Bool {
        if host.isEmpty || host.count > 253 {
            return false
        }
        if host.allSatisfy({ $0 == "." || $0.isASCIIDigit }) {
            return self.isValidIPv4(host)
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels {
            guard !label.isEmpty, label.count <= 63, label.first != "-", label.last != "-" else {
                return false
            }
            guard label.allSatisfy({ $0 == "-" || $0.isASCIIDigit || ("a" ... "z").contains($0) }) else {
                return false
            }
        }
        return true
    }

    private static func isValidIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else {
            return false
        }
        for part in parts {
            // No leading zeros, as the Android client's pattern: "010" is ambiguous (octal to some resolvers).
            guard !part.isEmpty, part.count <= 3, !(part.count > 1 && part.first == "0"), let value = Int(part), value <= 255 else {
                return false
            }
        }
        return true
    }

    /// A plain secret, a `dd` (random padding) one, or an `ee` (fake TLS) one with its domain, whose bytes must be text:
    /// MtProtoKit refuses a fake TLS domain that is not UTF-8.
    public static func isValidSecret(_ secret: String) -> Bool {
        guard secret.count % 2 == 0, secret.allSatisfy({ $0.isASCIIDigit || ("a" ... "f").contains($0) }) else {
            return false
        }
        switch secret.count {
        case 32:
            return true
        case 34:
            return secret.hasPrefix("dd")
        default:
            guard secret.hasPrefix("ee"), secret.count >= 36, secret.count <= 34 + 2 * 253, let data = dataFromHex(secret) else {
                return false
            }
            return String(data: data.subdata(in: 17 ..< data.count), encoding: .utf8) != nil
        }
    }

    /// The entries to try, in order: the one that worked last (whether the list still has it or not), then the list's own
    /// order; entries in `skip` are left out.
    public static func candidates(_ list: [Entry], lastGood: Entry?, skip: Set<Entry>) -> [Entry] {
        var result: [Entry] = []
        if let lastGood, !skip.contains(lastGood) {
            result.append(lastGood)
        }
        for entry in list where !skip.contains(entry) && entry != lastGood {
            result.append(entry)
        }
        return result
    }

    /// The fastest proxy of a pinged batch (round trip times in seconds; nil or negative for one that did not answer), and
    /// the ones that failed. Ties go to the earlier entry: the list is best first.
    public static func pickFastest(_ batch: [Entry], pings: [Entry: Double]) -> (best: Entry?, failed: [Entry]) {
        var best: (entry: Entry, ping: Double)?
        var failed: [Entry] = []
        for entry in batch {
            guard let ping = pings[entry], ping >= 0.0 else {
                failed.append(entry)
                continue
            }
            if best == nil || ping < best!.ping {
                best = (entry, ping)
            }
        }
        return (best?.entry, failed)
    }
}

private extension Character {
    var isASCIIDigit: Bool {
        return ("0" ... "9").contains(self)
    }
}

private func dataFromHex(_ string: String) -> Data? {
    guard string.count % 2 == 0 else {
        return nil
    }
    var data = Data(capacity: string.count / 2)
    var index = string.startIndex
    while index < string.endIndex {
        let next = string.index(index, offsetBy: 2)
        guard let byte = UInt8(string[index ..< next], radix: 16) else {
            return nil
        }
        data.append(byte)
        index = next
    }
    return data
}
