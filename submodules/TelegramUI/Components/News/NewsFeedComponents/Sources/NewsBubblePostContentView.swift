import Foundation
import UIKit
import AsyncDisplayKit
import Display
import AccountContext
import TelegramCore
import ChatMessageItemView
import NewsFeedSupport

/// A Bubbles row's content (`NewsFeedDisplayMode.bubbles`): the post as its chat draws it, one chat message item
/// (`SharedAccountContext.makeChatMessageFeedBubbleItem`) at the row's left edge, so its tail and the room it keeps for
/// the run's avatar (`NewsBubbleAvatarAttachedItem`) are the chat's. The bubble shows the whole post, its media, status
/// line, reactions and comments button; the row draws nothing else of the post.
final class NewsBubblePostContentView: UIView {
    private let slot = NewsBubbleSlot()
    private var isRelayoutScheduled = false

    /// The bubble asked for a layout its size does not hold (a quote toggled, a widget grown): the row lays itself
    /// out again, its height being the list's.
    var requestRowLayout: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.addSubview(self.slot.containerNode.view)
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        self.slot.isInWindow = self.window != nil
    }

    private func scheduleRelayout() {
        guard !self.isRelayoutScheduled else {
            return
        }
        self.isRelayoutScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }
            self.isRelayoutScheduled = false
            if self.slot.relayoutInPlace() == .rowLayout {
                self.requestRowLayout?()
            }
        }
    }

    /// Whether `gesture` at `point` (in this view) is the bubble's own (a link, media, a reaction, the comments
    /// button): the row's tap and long press leave it alone.
    func ownsGesture(_ gesture: TapLongTapOrDoubleTapGesture, at point: CGPoint) -> Bool {
        return self.slot.ownsGesture(gesture, at: point, in: self)
    }

    func transitionNode(id: EngineMessage.Id, media: EngineMedia) -> NewsGalleryTransition? {
        return self.slot.transitionNode(id: id, media: media)
    }

    /// Lays the bubble out at the row's width and returns the row's height (`newsBubbleRowHeight`).
    func update(component: NewsFeedPostComponent, content: NewsFeedPostExpandedContent, width: CGFloat, synchronousLoad: Bool) -> CGFloat {
        let context = component.context
        // A sponsored post's ad attribute goes, as in Expanded: with it the chat draws its own ad instead of the post.
        // The reactions and the comments thread stay: the bubble draws them as in the chat.
        let messages = component.messages.map { message -> EngineMessage in
            guard message.adAttribute != nil else {
                return message
            }
            return EngineMessage(message._asMessage().withUpdatedAttributes(message.attributes.filter { !($0 is AdMessageAttribute) }))
        }
        guard !messages.isEmpty else {
            self.slot.hide()
            return newsBubbleRowHeight(contentBottom: 0.0)
        }
        let actions = ChatMessageFeedItemActions(openUrl: { url in
            content.openUrl(url)
        }, openMessage: { message in
            // As Expanded's bubble: the screen opens the message's media, the viewer zooming from the bubble's node
            // (`transitionNode`).
            return content.openMedia(message, nil, nil)
        }, openPeer: { peer in
            content.openPeer(peer)
        }, openInstantPage: { message in
            content.openInstantPage(message)
        }, navigateToMessage: { id in
            content.openMessage(id)
        }, requestUpdate: { [weak self] in
            self?.scheduleRelayout()
        }, textSelection: content.textSelection, searchTextHighlight: component.searchQuery, toggleReaction: content.toggleReaction, openComments: content.openComments)
        let item = context.sharedContext.makeChatMessageFeedBubbleItem(context: context, messages: messages, presentationData: content.presentationData, accountPeer: content.accountPeer, availableReactions: content.availableReactions, backgroundNode: content.wallpaperNode, actions: actions)
        self.slot.update(item: item, width: width, synchronousLoad: synchronousLoad)
        self.slot.setTextSelectionAvailable(content.textSelection != nil)
        let contentBottom = self.slot.place(origin: CGPoint())
        return newsBubbleRowHeight(contentBottom: contentBottom)
    }
}
