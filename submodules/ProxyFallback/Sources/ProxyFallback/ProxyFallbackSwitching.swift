import Foundation
import SwiftSignalKit
import TelegramCore
import TelegramUIPreferences
import ProxyFallbackCore

extension ProxyFallbackList.Entry {
    /// The proxy as the connection and the proxy list store it.
    var serverSettings: ProxyServerSettings {
        return ProxyServerSettings(host: self.host, port: self.port, connection: .mtp(secret: self.secretData))
    }

    /// The list entry a stored proxy stands for: an MTProto proxy whose secret the list could carry, else nil.
    init?(_ server: ProxyServerSettings) {
        guard case let .mtp(secret) = server.connection else {
            return nil
        }
        let hex = secret.map { String(format: "%02x", $0) }.joined()
        guard ProxyFallbackList.isValidSecret(hex) else {
            return nil
        }
        self.init(host: server.host, port: server.port, secret: hex)
    }
}

/// Whether two stored proxies are the same list entry (the host's case aside).
private func isSameEntry(_ lhs: ProxyServerSettings, _ rhs: ProxyServerSettings) -> Bool {
    if lhs == rhs {
        return true
    }
    guard let lhs = ProxyFallbackList.Entry(lhs), let rhs = ProxyFallbackList.Entry(rhs) else {
        return false
    }
    return lhs == rhs
}

/// The changes the fallback makes to the user's proxy settings. Each runs inside one account manager transaction with the
/// fallback's own state, so the two entries never disagree (`ProxyFallbackSettings`).
enum ProxyFallbackSwitching {
    /// Switches the connection to `server`, putting it at the top of the proxy list in place of the previous proxy of
    /// ours (and of a proxy of ours the user moved away from). A proxy the user saved keeps its place and stays theirs.
    static func apply(_ server: ProxyServerSettings, proxy: inout ProxySettings, fallback: inout ProxyFallbackSettings, markGood: Bool) {
        var ours: [ProxyServerSettings] = []
        if let active = fallback.activeServer, fallback.activeAdded {
            ours.append(active)
        }
        if let orphan = fallback.orphan {
            ours.append(orphan)
        }

        let stored: ProxyServerSettings
        let added: Bool
        if let existing = proxy.servers.first(where: { isSameEntry($0, server) }) {
            stored = existing
            // It stays ours if we added it before, as the active proxy or one the user moved away from.
            added = ours.contains(where: { isSameEntry($0, server) })
        } else {
            stored = server
            proxy.servers.insert(server, at: 0)
            added = true
        }
        proxy.servers.removeAll(where: { candidate in
            return !isSameEntry(candidate, server) && ours.contains(where: { isSameEntry($0, candidate) })
        })
        proxy.enabled = true
        proxy.activeServer = stored

        fallback.activeServer = stored
        fallback.activeAdded = added
        fallback.orphan = nil
        if markGood {
            fallback.lastGood = stored
        }
    }

    /// Drops our proxy and goes back to a direct connection. Returns whether there was one in use.
    @discardableResult
    static func drop(proxy: inout ProxySettings, fallback: inout ProxyFallbackSettings) -> Bool {
        guard let active = fallback.activeServer else {
            return false
        }
        guard fallback.isInUse(proxySettings: proxy) else {
            self.release(fallback: &fallback)
            return false
        }
        proxy.enabled = false
        if fallback.activeAdded {
            proxy.servers.removeAll(where: { $0 == active })
            if proxy.activeServer == active {
                proxy.activeServer = nil
            }
        }
        fallback.activeServer = nil
        fallback.activeAdded = false
        return true
    }

    /// Forgets our proxy without touching the connection: the user picked another one or turned the proxy off. The list
    /// keeps it until the next switch.
    static func release(fallback: inout ProxyFallbackSettings) {
        if fallback.activeAdded, let active = fallback.activeServer {
            fallback.orphan = active
        }
        fallback.activeServer = nil
        fallback.activeAdded = false
    }
}

/// Runs `f` on both entries in one transaction and returns what it returned.
func updateProxyFallbackState<T>(accountManager: AccountManager<TelegramAccountManagerTypes>, _ f: @escaping (inout ProxySettings, inout ProxyFallbackSettings) -> T) -> Signal<T, NoError> {
    return accountManager.transaction { transaction -> T in
        var proxy = transaction.getSharedData(SharedDataKeys.proxySettings)?.get(ProxySettings.self) ?? .defaultSettings
        var fallback = transaction.getSharedData(ApplicationSpecificSharedDataKeys.proxyFallbackSettings)?.get(ProxyFallbackSettings.self) ?? .defaultSettings
        let previousProxy = proxy
        let previousFallback = fallback
        let result = f(&proxy, &fallback)
        if proxy != previousProxy {
            transaction.updateSharedData(SharedDataKeys.proxySettings, { _ in
                return EnginePreferencesEntry(proxy)
            })
        }
        if fallback != previousFallback {
            transaction.updateSharedData(ApplicationSpecificSharedDataKeys.proxyFallbackSettings, { _ in
                return EnginePreferencesEntry(fallback)
            })
        }
        return result
    }
}

/// Settings ▸ Proxy ▸ "Connect automatically". Turning it off also drops the proxy the fallback picked, if it is in use.
public func updateProxyFallbackEnabled(accountManager: AccountManager<TelegramAccountManagerTypes>, enabled: Bool) -> Signal<Never, NoError> {
    return updateProxyFallbackState(accountManager: accountManager, { proxy, fallback -> Void in
        fallback.enabled = enabled
        if !enabled {
            ProxyFallbackSwitching.drop(proxy: &proxy, fallback: &fallback)
        }
    })
    |> ignoreValues
}
