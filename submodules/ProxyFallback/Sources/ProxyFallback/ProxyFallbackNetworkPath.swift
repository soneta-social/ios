import Foundation
// Network.framework alone: TelegramCore's `Network` class would make the name ambiguous in a file that imports both.
import Network

/// Tells when the device moves to another network (Wi-Fi to cellular, another Wi-Fi), as an identity string that changes
/// with it: the interfaces in use and the gateways. Another network may block other proxies, or nothing at all.
final class ProxyFallbackNetworkPath {
    private let monitor = NWPathMonitor()

    /// `updated` runs on the main queue with the identity of each path the system reports, nil while there is none.
    init(updated: @escaping (String?) -> Void) {
        self.monitor.pathUpdateHandler = { path in
            let identity: String?
            if path.status == .satisfied {
                let interfaces = path.availableInterfaces.map { "\($0.type):\($0.name)" }
                let gateways = path.gateways.map { "\($0)" }.sorted()
                identity = (interfaces + gateways).joined(separator: ",")
            } else {
                identity = nil
            }
            DispatchQueue.main.async {
                updated(identity)
            }
        }
        self.monitor.start(queue: DispatchQueue(label: "ProxyFallbackNetworkPath", qos: .utility))
    }

    deinit {
        self.monitor.cancel()
    }
}
