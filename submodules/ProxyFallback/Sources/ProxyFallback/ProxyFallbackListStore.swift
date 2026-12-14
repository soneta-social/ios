import Foundation
import SwiftSignalKit
import TelegramCore
import ProxyFallbackCore

/// Where the proxy list comes from: downloaded from the proxy-list branch (which a workflow refreshes hourly, from GitHub or
/// jsDelivr, this repository's or Soneta for Android's, which publish the same list), the last download kept on disk, and
/// the copy bundled with the app for a first launch.
final class ProxyFallbackListStore {
    static let urls: [URL] = [
        "https://raw.githubusercontent.com/soneta-social/ios/proxy-list/proxies.txt",
        "https://cdn.jsdelivr.net/gh/soneta-social/ios@proxy-list/proxies.txt",
        "https://raw.githubusercontent.com/soneta-social/android/proxy-list/proxies.txt",
        "https://cdn.jsdelivr.net/gh/soneta-social/android@proxy-list/proxies.txt",
    ].compactMap(URL.init(string:))

    static let maxBytes = 256 * 1024
    static let downloadTimeout: Double = 10.0

    private let cachePath: String
    private let bundledPath: String?
    private let queue = Queue(name: "ProxyFallbackListStore", qos: .utility)

    init(directoryPath: String, bundledPath: String?) {
        self.cachePath = directoryPath + "/proxies.txt"
        self.bundledPath = bundledPath
        let _ = try? FileManager.default.createDirectory(atPath: directoryPath, withIntermediateDirectories: true)
    }

    /// The last download and when it was made, else the bundled copy with the time 0 (due for a refresh). Reads the disk.
    func load() -> (entries: [ProxyFallbackList.Entry], time: Double) {
        if let data = try? Data(contentsOf: URL(fileURLWithPath: self.cachePath)), data.count <= ProxyFallbackListStore.maxBytes {
            let entries = ProxyFallbackList.parse(String(data: data, encoding: .utf8))
            if !entries.isEmpty {
                let attributes = try? FileManager.default.attributesOfItem(atPath: self.cachePath)
                let time = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0.0
                return (entries, time)
            }
        }
        if let bundledPath = self.bundledPath, let text = try? String(contentsOfFile: bundledPath, encoding: .utf8) {
            return (ProxyFallbackList.parse(text), 0.0)
        }
        return ([], 0.0)
    }

    /// Downloads the list from the first source that has it, keeps it on disk, and puts it, or nothing.
    func download() -> Signal<[ProxyFallbackList.Entry]?, NoError> {
        let cachePath = self.cachePath
        return ProxyFallbackListStore.download(urls: ProxyFallbackListStore.urls)
        |> deliverOn(self.queue)
        |> map { text -> [ProxyFallbackList.Entry]? in
            guard let text else {
                return nil
            }
            let entries = ProxyFallbackList.parse(text)
            if entries.isEmpty {
                return nil
            }
            let _ = try? text.data(using: .utf8)?.write(to: URL(fileURLWithPath: cachePath), options: .atomic)
            return entries
        }
    }

    private static func download(urls: [URL]) -> Signal<String?, NoError> {
        guard let url = urls.first else {
            return .single(nil)
        }
        return self.download(url: url)
        |> mapToSignal { text -> Signal<String?, NoError> in
            if let text {
                return .single(text)
            }
            return self.download(urls: Array(urls.dropFirst()))
        }
    }

    private static func download(url: URL) -> Signal<String?, NoError> {
        return Signal { subscriber in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = ProxyFallbackListStore.downloadTimeout
            configuration.timeoutIntervalForResource = ProxyFallbackListStore.downloadTimeout * 2.0
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: configuration)
            var request = URLRequest(url: url)
            request.setValue("Soneta", forHTTPHeaderField: "User-Agent")
            let task = session.dataTask(with: request, completionHandler: { data, response, error in
                var text: String?
                if let data, error == nil, (response as? HTTPURLResponse)?.statusCode == 200, data.count <= ProxyFallbackListStore.maxBytes, let value = String(data: data, encoding: .utf8), value.contains("tg://proxy?") {
                    text = value
                } else {
                    Logger.shared.log("ProxyFallback", "cannot download \(url.host ?? ""): \(error?.localizedDescription ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")")
                }
                subscriber.putNext(text)
                subscriber.putCompletion()
            })
            task.resume()
            return ActionDisposable {
                task.cancel()
                session.finishTasksAndInvalidate()
            }
        }
    }
}
