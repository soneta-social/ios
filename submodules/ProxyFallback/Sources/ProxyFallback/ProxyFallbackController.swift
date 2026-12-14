import Foundation
import SwiftSignalKit
import TelegramCore
import TelegramUIPreferences
import ProxyFallbackCore

/// Connects through a public MTProto proxy when Telegram cannot be reached directly, for users in countries that block it,
/// and moves to the next proxy when the one in use stops working. A port of Soneta for Android's controller of the same
/// name, with the same rules and timings unless noted.
///
/// - Telegram counts as unreachable when the network the app shows (the primary account's, or the login's) stays
///   "connecting" for `unreachableDelay` with the device online, the app in the foreground and no proxy on.
/// - The proxies come from `ProxyFallbackListStore`: downloaded from the proxy-list branch, which a workflow refreshes
///   hourly, kept on disk, and bundled with the app for a first launch.
/// - A batch of proxies is pinged (MtProtoKit's req_pq_multi through each, `ProxyServersStatuses`) and the fastest that
///   answers is switched on. The ping needs no auth key, so a fresh install finds a proxy the same way; Android has to
///   switch proxies on one by one there.
/// - The proxy in use is put in the proxy list, marked "auto"; the next one replaces it. A proxy the user picks or adds is
///   never touched, and turning ours off stops the fallback until the app restarts. The chat list does not show the
///   sponsor channel of our proxy (`automaticProxyIsInUse`).
/// - Now and then, and when the device changes networks, the datacenter is asked directly
///   (`probeDatacenterWithoutProxy`); if it answers, the proxy goes. If the direct connection then fails all the same, a
///   proxy comes back and the checks back off.
///
/// Its state that outlives a launch is `ProxyFallbackSettings`, written in one transaction with the `ProxySettings` it
/// changes. Everything here runs on the main queue.
public final class ProxyFallbackController {
    /// How long "connecting" lasts before Telegram counts as unreachable.
    private static let unreachableDelay: Double = 12.0
    /// How long "connecting" through our proxy lasts before it counts as dead.
    private static let proxyDeadDelay: Double = 15.0
    /// How long a batch of pings may take, and how long to wait for more once one has answered.
    private static let checkTimeout: Double = 15.0
    private static let checkSettle: Double = 1.5
    /// Android pings 8 at a time; here pings are also how a fresh install finds a proxy, so twice as many go at once.
    private static let checkBatch = 16
    /// A proxy that failed is skipped this long, unless the device changes networks.
    private static let failedCooldown: Double = 30.0 * 60.0
    /// When every proxy has failed, the search starts over after this.
    private static let exhaustedRetryDelay: Double = 60.0
    private static let listMaxAge: Double = 60.0 * 60.0
    private static let listRetryDelay: Double = 60.0
    private static let probeTick: Double = 5.0 * 60.0
    private static let probeMinGap: Double = 60.0
    private static let probeTimeout: Double = 10.0

    private struct PingBatch {
        let id: Int
        let entries: [ProxyFallbackList.Entry]
        var pings: [ProxyFallbackList.Entry: Double]
        var answered: Bool
    }

    private let accountManager: AccountManager<TelegramAccountManagerTypes>
    private let listStore: ProxyFallbackListStore
    private let announce: () -> Void

    private var settings: (fallback: ProxyFallbackSettings, proxy: ProxySettings)?
    private var network: Network?
    private var status: ConnectionStatus?
    private var inForeground = false

    private var list: [ProxyFallbackList.Entry]?
    private var listTime: Double = 0.0
    private var fetching = false
    private var lastFetchAttempt: Double = 0.0
    private var failedAt: [ProxyFallbackList.Entry: Double] = [:]

    /// The user switched our proxy off: the connection is left alone until the app restarts.
    private var suppressed = false
    private var searching = false
    private var searchId = 0
    private var nextBatchId = 0
    private var batch: PingBatch?
    private var pingStatuses: ProxyServersStatuses?
    private var waitingForList = false
    private var announceWhenConnected = false
    private var announcePending = false
    /// When the proxy was dropped because the datacenter answered directly; nil otherwise.
    private var directTrialAt: Double?
    private var lastProbeAt: Double = 0.0
    private var probing = false
    private var pathIdentity: String?

    private var stuckTimer: SwiftSignalKit.Timer?
    private var searchTimer: SwiftSignalKit.Timer?
    private var probeTimer: SwiftSignalKit.Timer?
    private var networkPath: ProxyFallbackNetworkPath?
    private let disposables = DisposableSet()
    private let pingDisposable = MetaDisposable()
    private let probeDisposable = MetaDisposable()
    private let listDisposable = MetaDisposable()

    /// A search `TG_PROXY_FALLBACK_FORCE_SEARCH` started (debug builds), which Telegram answering does not end.
    private var isForcedSearch = false

    #if DEBUG
    /// `TG_PROXY_FALLBACK_PROBE_INTERVAL=<seconds>` probes that often while a proxy of ours is in use.
    private let debugProbeInterval: Double? = ProcessInfo.processInfo.environment["TG_PROXY_FALLBACK_PROBE_INTERVAL"].flatMap(Double.init)
    #endif

    /// - Parameters:
    ///   - network: the network the app shows: the primary account's, or the login's when there is none.
    ///   - cachePath: a directory for the downloaded list.
    ///   - bundledListPath: the list bundled with the app.
    ///   - announce: tells the user that the fallback connected through a proxy, with a way to its settings.
    public init(accountManager: AccountManager<TelegramAccountManagerTypes>, network: Signal<Network?, NoError>, inForeground: Signal<Bool, NoError>, cachePath: String, bundledListPath: String?, announce: @escaping () -> Void) {
        self.accountManager = accountManager
        self.listStore = ProxyFallbackListStore(directoryPath: cachePath, bundledPath: bundledListPath)
        self.announce = announce

        self.disposables.add((proxyFallbackSettingsAndProxySettings(accountManager: accountManager)
        |> deliverOnMainQueue).start(next: { [weak self] settings in
            self?.updateSettings(settings)
        }))
        self.disposables.add((network
        |> distinctUntilChanged(isEqual: { $0 === $1 })
        |> mapToSignal { network -> Signal<(Network?, ConnectionStatus?), NoError> in
            guard let network else {
                return .single((nil, nil))
            }
            return network.connectionStatus
            |> map { status -> (Network?, ConnectionStatus?) in
                return (network, status)
            }
        }
        |> deliverOnMainQueue).start(next: { [weak self] network, status in
            guard let self else {
                return
            }
            self.network = network
            self.status = status
            self.onConnectionState()
        }))
        self.disposables.add((inForeground
        |> distinctUntilChanged
        |> deliverOnMainQueue).start(next: { [weak self] inForeground in
            guard let self else {
                return
            }
            self.inForeground = inForeground
            if inForeground {
                self.onConnectionState()
            }
        }))

        self.networkPath = ProxyFallbackNetworkPath(updated: { [weak self] identity in
            self?.onNetworkPath(identity)
        })
        var probeTick = ProxyFallbackController.probeTick
        #if DEBUG
        if let debugProbeInterval = self.debugProbeInterval {
            probeTick = debugProbeInterval
        }
        #endif
        self.probeTimer = SwiftSignalKit.Timer(timeout: probeTick, repeat: true, completion: { [weak self] in
            self?.onProbeTick()
        }, queue: .mainQueue())
        self.probeTimer?.start()

        #if DEBUG
        // `TG_PROXY_FALLBACK_FORCE_SEARCH=1`: a search as if Telegram were unreachable, 5 s after launch, to check the
        // search, the switch and the toast on a network that blocks nothing.
        if ProcessInfo.processInfo.environment["TG_PROXY_FALLBACK_FORCE_SEARCH"] == "1" {
            Queue.mainQueue().after(5.0, { [weak self] in
                guard let self, let settings = self.settings, settings.fallback.enabled, !self.searching, settings.proxy.effectiveActiveServer == nil else {
                    return
                }
                self.log("forced search (TG_PROXY_FALLBACK_FORCE_SEARCH)")
                self.startSearch(announce: true)
                self.isForcedSearch = self.searching
            })
        }
        #endif
    }

    deinit {
        self.disposables.dispose()
        self.pingDisposable.dispose()
        self.probeDisposable.dispose()
        self.listDisposable.dispose()
        self.stuckTimer?.invalidate()
        self.searchTimer?.invalidate()
        self.probeTimer?.invalidate()
    }

    // MARK: - State

    private func updateSettings(_ settings: (fallback: ProxyFallbackSettings, proxy: ProxySettings)) {
        let previous = self.settings
        self.settings = settings
        if previous == nil {
            // A proxy of ours from an earlier launch that is no longer in use: forgotten, not taken as turned off. The
            // release is applied here at once, as its transaction will, so that `syncActive` does not see it first.
            if settings.fallback.activeServer != nil && !settings.fallback.isInUse(proxySettings: settings.proxy) {
                var fallback = settings.fallback
                ProxyFallbackSwitching.release(fallback: &fallback)
                self.settings = (fallback, settings.proxy)
                self.releaseActive()
            }
        } else if let previous, previous.fallback.enabled != settings.fallback.enabled {
            if settings.fallback.enabled {
                self.suppressed = false
            } else {
                self.log("turned off")
                self.abortSearch()
                self.announcePending = false
            }
        }
        self.onConnectionState()
    }

    private var oursInUse: Bool {
        guard let settings = self.settings else {
            return false
        }
        return settings.fallback.isInUse(proxySettings: settings.proxy)
    }

    private var proxyEnabled: Bool {
        return self.settings?.proxy.effectiveActiveServer != nil
    }

    /// Notices that the proxy in use is no longer ours: the user switched it off or picked another one.
    private func syncActive() {
        guard let settings = self.settings, settings.fallback.activeServer != nil, !settings.fallback.isInUse(proxySettings: settings.proxy) else {
            return
        }
        if !settings.proxy.enabled && !self.suppressed {
            self.log("turned off by the user")
            self.suppressed = true
        }
        self.abortSearch()
        self.announcePending = false
        // Applied here at once, as the transaction will, so that the next look before its result arrives finds it done.
        var fallback = settings.fallback
        ProxyFallbackSwitching.release(fallback: &fallback)
        self.settings = (fallback, settings.proxy)
        self.releaseActive()
    }

    // MARK: - Detection

    private func onConnectionState() {
        self.stuckTimer?.invalidate()
        self.stuckTimer = nil
        self.syncActive()
        guard let settings = self.settings, settings.fallback.enabled, let status = self.status else {
            return
        }
        switch status {
        case let .online(proxyAddress), let .updating(proxyAddress):
            if self.searching && !self.proxyEnabled && proxyAddress == nil && !self.isForcedSearch {
                self.log("Telegram answers again")
                self.abortSearch()
            }
            // The direct connection works after a probe dropped the proxy (not the proxy's connection, still reported
            // until the switch reaches it).
            if !self.proxyEnabled, proxyAddress == nil, self.directTrialAt != nil {
                self.directTrialAt = nil
                self.setProbeInterval(ProxyFallbackSettings.minimumProbeInterval)
            }
            // Only once the connection is up through the proxy: the status the switch finds may still be the old
            // connection's.
            if self.announcePending && self.oursInUse && proxyAddress != nil {
                self.announcePending = false
                self.log("connected through the proxy")
                self.announce()
            }
        case .waitingForNetwork:
            break
        case let .connecting(proxyAddress, _):
            if self.searching {
                return
            }
            if proxyAddress == nil && !self.proxyEnabled && !self.suppressed {
                self.scheduleStuckCheck(ProxyFallbackController.unreachableDelay)
            } else if proxyAddress != nil && self.oursInUse {
                self.scheduleStuckCheck(ProxyFallbackController.proxyDeadDelay)
            }
        }
    }

    private func scheduleStuckCheck(_ delay: Double) {
        self.stuckTimer?.invalidate()
        self.stuckTimer = SwiftSignalKit.Timer(timeout: delay, repeat: false, completion: { [weak self] in
            self?.onStuck()
        }, queue: .mainQueue())
        self.stuckTimer?.start()
    }

    private func onStuck() {
        self.stuckTimer = nil
        self.syncActive()
        guard let settings = self.settings, settings.fallback.enabled, !self.searching, case let .connecting(proxyAddress, _)? = self.status else {
            return
        }
        let blocked = proxyAddress == nil && !self.proxyEnabled && !self.suppressed
        let dead = proxyAddress != nil && self.oursInUse
        guard blocked || dead else {
            return
        }
        if !self.inForeground {
            // The connection holds back in the background; look again later rather than judge it now.
            self.scheduleStuckCheck(ProxyFallbackController.unreachableDelay)
            return
        }
        if dead {
            if let active = settings.fallback.activeServer, let entry = ProxyFallbackList.Entry(active) {
                self.log("\(entry.host) stopped working")
                self.failedAt[entry] = self.now
            }
            self.startSearch(announce: false)
        } else {
            let afterTrial = self.directTrialAt != nil
            if afterTrial {
                // The datacenter answered the probe, but the connection could not do without a proxy: probe less often.
                self.directTrialAt = nil
                self.setProbeInterval(min(settings.fallback.probeInterval * 2.0, ProxyFallbackSettings.maximumProbeInterval))
            }
            self.log("Telegram is unreachable")
            self.startSearch(announce: !afterTrial)
        }
    }

    // MARK: - Search

    private func startSearch(announce: Bool) {
        self.searching = true
        self.searchId += 1
        self.waitingForList = false
        self.announceWhenConnected = announce
        self.loadList()
        self.refreshList(force: false)
        self.searchNext()
    }

    private func searchNext() {
        guard self.searching, let settings = self.settings else {
            return
        }
        let lastGood = settings.fallback.lastGood.flatMap(ProxyFallbackList.Entry.init)
        let candidates = ProxyFallbackList.candidates(self.list ?? [], lastGood: lastGood, skip: self.recentlyFailed())
        if candidates.isEmpty {
            if self.fetching {
                self.waitingForList = true
                return
            }
            // Every proxy has failed: start over in a while, with whatever list there is by then.
            self.log("no proxy works")
            self.failedAt.removeAll()
            self.endSearch()
            self.refreshList(force: true)
            self.scheduleStuckCheck(ProxyFallbackController.exhaustedRetryDelay)
            return
        }
        guard let network = self.network else {
            self.endSearch()
            return
        }
        self.pingBatch(Array(candidates.prefix(ProxyFallbackController.checkBatch)), network: network)
    }

    /// Pings a batch and switches to the fastest proxy that answers.
    private func pingBatch(_ entries: [ProxyFallbackList.Entry], network: Network) {
        self.nextBatchId += 1
        let id = self.nextBatchId
        let entryByServer = Dictionary(entries.map { ($0.serverSettings, $0) }, uniquingKeysWith: { first, _ in first })
        self.batch = PingBatch(id: id, entries: entries, pings: [:], answered: false)
        let statuses = ProxyServersStatuses(network: network, servers: .single(Array(entryByServer.keys)))
        self.pingStatuses = statuses
        self.setSearchTimer(ProxyFallbackController.checkTimeout, { [weak self] in
            self?.finishBatch(id: id)
        })
        self.pingDisposable.set((statuses.statuses()
        |> deliverOnMainQueue).start(next: { [weak self] values in
            guard let self, var batch = self.batch, batch.id == id else {
                return
            }
            for (server, status) in values {
                guard let entry = entryByServer[server] else {
                    continue
                }
                switch status {
                case .checking:
                    break
                case .notAvailable:
                    batch.pings[entry] = -1.0
                case let .available(roundTripTime):
                    batch.pings[entry] = roundTripTime
                }
            }
            let firstAnswer = !batch.answered && batch.pings.values.contains(where: { $0 >= 0.0 })
            if firstAnswer {
                batch.answered = true
            }
            self.batch = batch
            if batch.pings.count >= batch.entries.count {
                self.finishBatch(id: id)
            } else if firstAnswer {
                // The first answer: give the others a moment to beat it.
                self.setSearchTimer(ProxyFallbackController.checkSettle, { [weak self] in
                    self?.finishBatch(id: id)
                })
            }
        }))
    }

    private func finishBatch(id: Int) {
        guard self.searching, let batch = self.batch, batch.id == id else {
            return
        }
        self.batch = nil
        self.cancelSearchTimer()
        self.pingDisposable.set(nil)
        self.pingStatuses = nil

        let (best, failed) = ProxyFallbackList.pickFastest(batch.entries, pings: batch.pings)
        let now = self.now
        for entry in failed {
            self.failedAt[entry] = now
        }
        guard let best else {
            self.searchNext()
            return
        }
        if self.proxyEnabled && !self.oursInUse {
            // The user switched a proxy of their own on meanwhile: theirs stays.
            self.log("a proxy of the user's is on, stopping")
            self.endSearch()
            return
        }
        self.log("switching to \(best.host), ping \(Int((batch.pings[best] ?? 0.0) * 1000.0)) ms")
        self.apply(best)
        self.endSearch()
        if self.announceWhenConnected {
            self.announcePending = true
        }
    }

    private func abortSearch() {
        if self.searching {
            self.endSearch()
        }
    }

    private func endSearch() {
        self.searching = false
        self.isForcedSearch = false
        self.searchId += 1
        self.waitingForList = false
        self.batch = nil
        self.cancelSearchTimer()
        self.pingDisposable.set(nil)
        self.pingStatuses = nil
    }

    private func setSearchTimer(_ delay: Double, _ f: @escaping () -> Void) {
        self.searchTimer?.invalidate()
        self.searchTimer = SwiftSignalKit.Timer(timeout: delay, repeat: false, completion: f, queue: .mainQueue())
        self.searchTimer?.start()
    }

    private func cancelSearchTimer() {
        self.searchTimer?.invalidate()
        self.searchTimer = nil
    }

    private func recentlyFailed() -> Set<ProxyFallbackList.Entry> {
        let now = self.now
        var result = Set<ProxyFallbackList.Entry>()
        for (entry, time) in self.failedAt where now - time < ProxyFallbackController.failedCooldown {
            result.insert(entry)
        }
        return result
    }

    // MARK: - Switching

    private func apply(_ entry: ProxyFallbackList.Entry) {
        let server = entry.serverSettings
        let _ = updateProxyFallbackState(accountManager: self.accountManager, { proxy, fallback -> Void in
            ProxyFallbackSwitching.apply(server, proxy: &proxy, fallback: &fallback, markGood: true)
        }).start()
    }

    /// Drops our proxy and goes back to a direct connection.
    private func dropActive() {
        self.announcePending = false
        let _ = updateProxyFallbackState(accountManager: self.accountManager, { proxy, fallback -> Void in
            ProxyFallbackSwitching.drop(proxy: &proxy, fallback: &fallback)
        }).start()
    }

    /// Forgets our proxy if it is no longer in use, without touching the connection.
    private func releaseActive() {
        let _ = updateProxyFallbackState(accountManager: self.accountManager, { proxy, fallback -> Void in
            if fallback.activeServer != nil && !fallback.isInUse(proxySettings: proxy) {
                ProxyFallbackSwitching.release(fallback: &fallback)
            }
        }).start()
    }

    private func setProbeInterval(_ value: Double) {
        let _ = updateProxyFallbackState(accountManager: self.accountManager, { _, fallback -> Void in
            fallback.probeInterval = value
        }).start()
    }

    // MARK: - Direct probe

    private func onProbeTick() {
        self.syncActive()
        guard let settings = self.settings, settings.fallback.activeServer != nil, self.inForeground else {
            return
        }
        self.refreshList(force: false)
        var probeInterval = settings.fallback.probeInterval
        #if DEBUG
        if let debugProbeInterval = self.debugProbeInterval {
            probeInterval = debugProbeInterval
        }
        #endif
        if self.now - self.lastProbeAt >= probeInterval {
            self.probe()
        }
    }

    private func onNetworkPath(_ identity: String?) {
        guard let identity else {
            return
        }
        let changed = self.pathIdentity != nil && self.pathIdentity != identity
        self.pathIdentity = identity
        guard changed else {
            return
        }
        // Another network may block other proxies, or nothing at all.
        self.failedAt.removeAll()
        self.syncActive()
        if let settings = self.settings, settings.fallback.enabled, settings.fallback.activeServer != nil, self.now - self.lastProbeAt >= ProxyFallbackController.probeMinGap {
            self.probe()
        }
    }

    private func probe() {
        guard !self.probing, !self.searching, let network = self.network else {
            return
        }
        self.probing = true
        self.lastProbeAt = self.now
        self.probeDisposable.set((probeDatacenterWithoutProxy(network: network, timeout: ProxyFallbackController.probeTimeout)
        |> deliverOnMainQueue).start(next: { [weak self] reachable in
            guard let self else {
                return
            }
            self.probing = false
            self.syncActive()
            guard reachable, let settings = self.settings, settings.fallback.enabled, !self.searching, self.oursInUse else {
                return
            }
            self.log("Telegram answers directly, dropping the proxy")
            self.directTrialAt = self.now
            self.dropActive()
        }))
    }

    // MARK: - List

    private func loadList() {
        if self.list != nil {
            return
        }
        let (entries, time) = self.listStore.load()
        self.list = entries
        self.listTime = time
    }

    private func refreshList(force: Bool) {
        let now = self.now
        if self.fetching || now - self.lastFetchAttempt < ProxyFallbackController.listRetryDelay || (!force && now - self.listTime < ProxyFallbackController.listMaxAge) {
            return
        }
        self.fetching = true
        self.lastFetchAttempt = now
        self.listDisposable.set((self.listStore.download()
        |> deliverOnMainQueue).start(next: { [weak self] entries in
            guard let self else {
                return
            }
            self.fetching = false
            if let entries {
                self.log("downloaded \(entries.count) proxies")
                self.list = entries
                self.listTime = self.now
            }
            if self.waitingForList {
                self.waitingForList = false
                self.searchNext()
            }
        }))
    }

    // MARK: - Helpers

    private var now: Double {
        return Date().timeIntervalSince1970
    }

    private func log(_ text: String) {
        Logger.shared.log("ProxyFallback", text)
    }
}
