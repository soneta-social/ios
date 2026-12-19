import Foundation
import SwiftSignalKit
import TelegramCore
import AccountContext
import EntityKeyboard

/// Soneta 1.3 (as Soneta for Android): the round video messages kept in Saved Messages, for the media panel's
/// Videos tab. Pages of `messages.search` in the account's own chat with the round video filter, newest first; a round
/// video that is copy protected or disappears is left out, and a file met twice is shown once.
final class SavedRoundsContext {
    struct State: Equatable {
        var items: [GifPagerContentComponent.Item]
        var isLoading: Bool
        var loadMoreToken: String?
    }

    private static let pageSize: Int32 = 48

    private let context: AccountContext
    private let disposable = MetaDisposable()

    private var pages: [[EngineMessage]] = []
    private var searchState: SearchMessagesState?
    private var isLoadingPage = false
    private var isComplete = false
    private var generation = 0

    private(set) var state = State(items: [], isLoading: true, loadMoreToken: nil)
    var stateUpdated: ((State) -> Void)?

    init(context: AccountContext) {
        self.context = context
    }

    deinit {
        self.disposable.dispose()
    }

    /// Loads the first page again (a round video may have been saved or deleted since), keeping what is shown until
    /// it arrives.
    func reload() {
        self.generation += 1
        self.searchState = nil
        self.isComplete = false
        self.isLoadingPage = false
        self.loadPage(reset: true)
    }

    func loadMore(token: String) {
        guard token == self.state.loadMoreToken, !self.isLoadingPage, !self.isComplete else {
            return
        }
        self.loadPage(reset: false)
    }

    /// Drops a deleted message at once, before the next reload confirms it.
    func remove(messageId: EngineMessage.Id) {
        self.pages = self.pages.map { $0.filter { $0.id != messageId } }
        self.publish()
    }

    private func loadPage(reset: Bool) {
        let generation = self.generation
        let pageIndex = reset ? 0 : self.pages.count
        if !reset {
            self.pages.append([])
        }
        self.isLoadingPage = true
        self.publish()

        let location: SearchMessagesLocation = .peer(peerId: self.context.account.peerId, fromId: nil, tags: .roundVideo, reactions: nil, threadId: nil, minDate: nil, maxDate: nil)
        self.disposable.set((self.context.engine.messages.searchMessages(location: location, query: "", state: self.searchState, limit: SavedRoundsContext.pageSize)
        |> deliverOnMainQueue).start(next: { [weak self] result, searchState in
            guard let self, self.generation == generation else {
                return
            }
            let messages = result.messages.map(EngineMessage.init)
            if reset {
                self.pages = [messages]
            } else if pageIndex < self.pages.count {
                self.pages[pageIndex] = messages
            } else {
                return
            }
            self.searchState = searchState
            self.isComplete = result.completed || result.messages.isEmpty
            self.isLoadingPage = false
            self.publish()
        }))
    }

    private func publish() {
        var items: [GifPagerContentComponent.Item] = []
        var seenFileIds = Set<EngineMedia.Id>()
        for message in self.pages.joined() {
            guard let file = savedRoundFile(message), !seenFileIds.contains(file.fileId) else {
                continue
            }
            seenFileIds.insert(file.fileId)
            items.append(GifPagerContentComponent.Item(file: .message(message: MessageReference(message._asMessage()), media: file), contextResult: nil))
        }
        var loadMoreToken: String?
        if !self.isComplete && !self.isLoadingPage {
            loadMoreToken = "\(self.generation)-\(self.pages.count)"
        }
        let state = State(items: items, isLoading: self.isLoadingPage && items.isEmpty, loadMoreToken: loadMoreToken)
        if state != self.state {
            self.state = state
            self.stateUpdated?(state)
        }
    }
}

/// The round video of a Saved Messages message that may be sent again, as Android checks it: not copy protected, and
/// not a message that disappears.
func savedRoundFile(_ message: EngineMessage) -> TelegramMediaFile? {
    if message._asMessage().isCopyProtected() {
        return nil
    }
    for attribute in message.attributes {
        if attribute is AutoremoveTimeoutMessageAttribute || attribute is AutoclearTimeoutMessageAttribute {
            return nil
        }
    }
    for media in message.media {
        if let file = media as? TelegramMediaFile, file.isInstantVideo {
            return file
        }
    }
    return nil
}

/// The Saved Messages message a Videos tab item was made from.
func savedRoundMessageId(_ item: GifPagerContentComponent.Item) -> EngineMessage.Id? {
    if case let .message(message, _) = item.file {
        return message.id
    }
    return nil
}
