// Adapted from datasub-token/telegram-clips (b1668ce), GPL-2.0.
import AccountContext
import Foundation
import SwiftSignalKit
import TelegramCore

/// One clip: a channel post's video, with the channel it comes from.
struct ClipItem {
    let message: EngineMessage
    let file: TelegramMediaFile
    let peer: EnginePeer
    let subscribers: Int?

    var id: EngineMessage.Id {
        return self.message.id
    }
}

/// Keep media that can safely play and be shared without a reveal or consent step.
private func clipVideoFile(_ message: EngineMessage) -> TelegramMediaFile? {
    guard !message._asMessage().isCopyProtected(),
          !message.attributes.contains(where: { $0 is MediaSpoilerMessageAttribute || $0 is RestrictedContentMessageAttribute }) else {
        return nil
    }
    for case let file as TelegramMediaFile in message.media {
        guard file.isVideo, !file.isInstantVideo, !file.isAnimated,
              let duration = file.duration, let size = file.dimensions,
              ClipPolicy.accepts(duration: duration, width: size.width, height: size.height) else {
            continue
        }
        return file
    }
    return nil
}

/// Use the account's News source, including its local fallback. Clips never marks News posts as read.
final class ClipsFeed {
    private struct Page {
        let ids: [EngineMessage.Id]
        let loading: Bool
        let hasMore: Bool
        let hasError: Bool
    }

    private(set) var items: [ClipItem] = []
    private(set) var isLoading = true
    private(set) var hasError = false
    var updated: ((Bool) -> Void)?

    private let requestMore: () -> Void
    private let refreshFeed: () -> Void
    private var disposable: Disposable?
    private var hasMore = false
    private var lastPageIds: [EngineMessage.Id]?
    private var remainingPages = 3
    private var targetCount = 3
    private var refreshOrder = ClipRefresh<EngineMessage.Id>()
    private var checkSnapshot = true
    private var refreshQueued = false
    private let forYou: Bool

    init(context: AccountContext, source: EngineFeedSource, forYou: Bool) {
        self.forYou = forYou
        let engine = context.engine
        let pages: Signal<Page, NoError>
        if forYou {
            let feed = engine.feed.forYouFeedContext(source: source, requestsHeld: false)
            self.requestMore = { feed.loadMore() }
            self.refreshFeed = { feed.refresh() }
            pages = feed.state |> map { state in
                let ids = state.items.flatMap { item -> [EngineMessage.Id] in
                    if case let .post(entry) = item {
                        return entry.messageIds
                    }
                    return []
                }
                return Page(ids: ids, loading: !state.didLoadSnapshot || state.isLoadingMore || state.isRefreshing, hasMore: !state.isExhausted, hasError: state.hasError)
            }
        } else {
            let feed = engine.feed.addedFeedContext(filterId: 0, source: source, requestsHeld: false)
            self.requestMore = { feed.loadOlder() }
            self.refreshFeed = { feed.reload() }
            pages = feed.state |> map { state in
                return Page(ids: state.entries.flatMap(\.messageIds), loading: !state.didLoadSnapshot || state.isLoadingInitial || state.isLoadingOlder || state.isLoadingNewer, hasMore: state.hasOlder, hasError: state.hasError)
            }
        }

        self.disposable = (pages
        |> mapToSignal { page -> Signal<(Page, [ClipItem]), NoError> in
            if page.ids.isEmpty {
                return .single((page, []))
            }
            return engine.data.subscribe(TelegramEngine.EngineData.Item.Messages.Messages(ids: Set(page.ids)))
            |> mapToSignal { messages -> Signal<(Page, [ClipItem]), NoError> in
                var seen = Set<EngineMessage.Id>()
                let posts = page.ids.compactMap { id -> (EngineMessage, TelegramMediaFile, EnginePeer)? in
                    guard seen.insert(id).inserted, let message = messages[id],
                          let peer = message.enginePeers[id.peerId], case .channel = peer,
                          peer.restrictionText(platform: "ios", contentSettings: context.currentContentSettings.with { $0 }) == nil,
                          let file = clipVideoFile(message) else {
                        return nil
                    }
                    return (message, file, peer)
                }
                if posts.isEmpty {
                    return .single((page, []))
                }
                let peerIds = Set(posts.map { $0.0.id.peerId })
                return engine.data.get(EngineDataMap(peerIds.map(TelegramEngine.EngineData.Item.Peer.ParticipantCount.init(id:))))
                |> map { counts in
                    return (page, posts.map { message, file, peer in
                        ClipItem(message: message, file: file, peer: peer, subscribers: counts[message.id.peerId] ?? nil)
                    })
                }
            }
        }
        |> deliverOnMainQueue).start(next: { [weak self] page, items in
            guard let self else { return }
            self.isLoading = page.loading
            self.hasError = page.hasError
            self.hasMore = page.hasMore && self.lastPageIds != page.ids
            let initial = self.checkSnapshot
            if !page.ids.isEmpty || !page.loading { self.checkSnapshot = false }
            let refreshCached = initial && forYou && !page.loading && !page.ids.isEmpty
            let canContinue = !page.hasError && self.hasMore && self.remainingPages > 0
            let order = self.refreshOrder.order(items.map(\.id), finished: !page.loading && !canContinue)
            let byId = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            self.items = order.ids.compactMap { byId[$0] }
            if !page.loading {
                if refreshCached || self.refreshQueued {
                    self.refreshQueued = false
                    self.refresh()
                } else if canContinue && (self.refreshOrder.pending || items.count < self.targetCount) {
                    self.lastPageIds = page.ids
                    self.remainingPages -= 1
                    self.isLoading = true
                    self.requestMore()
                }
            }
            self.updated?(order.reset)
        })
    }

    func refresh() {
        if self.isLoading {
            self.refreshQueued = true
            return
        }
        if self.forYou {
            self.refreshOrder.begin(self.items.map(\.id))
        }
        self.targetCount = 3
        self.remainingPages = 3
        self.lastPageIds = nil
        self.isLoading = true
        self.refreshFeed()
    }

    func loadMore() {
        guard !self.isLoading, self.hasMore, !self.hasError else { return }
        self.targetCount = self.items.count + 1
        self.remainingPages = 2
        self.isLoading = true
        self.requestMore()
    }

    deinit {
        self.disposable?.dispose()
    }
}
