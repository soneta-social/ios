import Foundation
import TelegramCore
import SwiftSignalKit

/// The proxy fallback's switch and what it remembers across launches (`ProxyFallbackController`, which connects through a
/// public MTProto proxy when Telegram cannot be reached directly).
///
/// It is written in the same account manager transaction as the `ProxySettings` it changes, so a reader of both keys
/// always sees them agree: `activeServer` is in use exactly when `isInUse(proxySettings:)` says so.
public struct ProxyFallbackSettings: Codable, Equatable {
    /// The direct connection is checked this often while a proxy of ours is in use, doubling after each check that
    /// answered while the connection still could not do without the proxy, up to `maximumProbeInterval`.
    public static let minimumProbeInterval: Double = 30.0 * 60.0
    public static let maximumProbeInterval: Double = 24.0 * 60.0 * 60.0

    /// Settings ▸ Proxy ▸ "Connect automatically". On by default.
    public var enabled: Bool
    /// The proxy the fallback switched on, while it is the one in use; nil once the user picks another or turns it off.
    public var activeServer: ProxyServerSettings?
    /// Whether the fallback added `activeServer` to the user's proxy list (so it takes it away again), rather than
    /// switching on one the user had saved.
    public var activeAdded: Bool
    /// A proxy of ours the user moved away from: it stays in the list until the fallback switches proxies again.
    public var orphan: ProxyServerSettings?
    /// The proxy that worked last, tried first next time.
    public var lastGood: ProxyServerSettings?
    public var probeInterval: Double

    public static var defaultSettings: ProxyFallbackSettings {
        return ProxyFallbackSettings(enabled: true, activeServer: nil, activeAdded: false, orphan: nil, lastGood: nil, probeInterval: ProxyFallbackSettings.minimumProbeInterval)
    }

    public init(enabled: Bool, activeServer: ProxyServerSettings?, activeAdded: Bool, orphan: ProxyServerSettings?, lastGood: ProxyServerSettings?, probeInterval: Double) {
        self.enabled = enabled
        self.activeServer = activeServer
        self.activeAdded = activeAdded
        self.orphan = orphan
        self.lastGood = lastGood
        self.probeInterval = probeInterval
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        self.enabled = ((try? container.decodeIfPresent(Int32.self, forKey: "enabled")) ?? 1) != 0
        self.activeServer = try? container.decodeIfPresent(ProxyServerSettings.self, forKey: "activeServer")
        self.activeAdded = ((try? container.decodeIfPresent(Int32.self, forKey: "activeAdded")) ?? 0) != 0
        self.orphan = try? container.decodeIfPresent(ProxyServerSettings.self, forKey: "orphan")
        self.lastGood = try? container.decodeIfPresent(ProxyServerSettings.self, forKey: "lastGood")
        let probeInterval = (try? container.decodeIfPresent(Double.self, forKey: "probeInterval")) ?? ProxyFallbackSettings.minimumProbeInterval
        self.probeInterval = min(max(probeInterval, ProxyFallbackSettings.minimumProbeInterval), ProxyFallbackSettings.maximumProbeInterval)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode((self.enabled ? 1 : 0) as Int32, forKey: "enabled")
        try container.encodeIfPresent(self.activeServer, forKey: "activeServer")
        try container.encode((self.activeAdded ? 1 : 0) as Int32, forKey: "activeAdded")
        try container.encodeIfPresent(self.orphan, forKey: "orphan")
        try container.encodeIfPresent(self.lastGood, forKey: "lastGood")
        try container.encode(self.probeInterval, forKey: "probeInterval")
    }

    /// Whether the proxy in use is the one the fallback switched on, not one the user chose.
    public func isInUse(proxySettings: ProxySettings) -> Bool {
        guard let activeServer = self.activeServer else {
            return false
        }
        return proxySettings.enabled && proxySettings.activeServer == activeServer
    }
}

/// Both entries the proxy fallback reads, from one account manager view, so that they agree.
public func proxyFallbackSettingsAndProxySettings(accountManager: AccountManager<TelegramAccountManagerTypes>) -> Signal<(fallback: ProxyFallbackSettings, proxy: ProxySettings), NoError> {
    return accountManager.sharedData(keys: [SharedDataKeys.proxySettings, ApplicationSpecificSharedDataKeys.proxyFallbackSettings])
    |> map { sharedData -> (fallback: ProxyFallbackSettings, proxy: ProxySettings) in
        let fallback = sharedData.entries[ApplicationSpecificSharedDataKeys.proxyFallbackSettings]?.get(ProxyFallbackSettings.self) ?? .defaultSettings
        let proxy = sharedData.entries[SharedDataKeys.proxySettings]?.get(ProxySettings.self) ?? .defaultSettings
        return (fallback, proxy)
    }
}

/// Whether the connection goes through a proxy the fallback picked. The chat list hides that proxy's sponsor channel:
/// the user chose neither.
public func automaticProxyIsInUse(accountManager: AccountManager<TelegramAccountManagerTypes>) -> Signal<Bool, NoError> {
    return proxyFallbackSettingsAndProxySettings(accountManager: accountManager)
    |> map { settings -> Bool in
        return settings.fallback.isInUse(proxySettings: settings.proxy)
    }
    |> distinctUntilChanged
}
