import Foundation
import UIKit
import AsyncDisplayKit
import Display
import AccountContext
import TelegramCore
import TelegramPresentationData
import ChatMessageItemView
import NewsFeedSupport

/// The link a cut Bubbles post's Show more carries: its tap shows the rest instead of opening anything.
private let newsBubbleShowMoreUrl = "tg-news-bubble://show-more"

/// A cut post's message for its bubble: the text's first `cutLength` UTF-16 units and …, with the entities over the
/// kept text (`newsCollapsedTextEntities`, so the cut is drawn as the start of the whole text), then Show more on a line
/// of its own as a link (`newsBubbleShowMoreUrl`). Its reactions, views and thread stay: the bubble draws them as in
/// the chat, unlike Expanded's `newsBubbleMessage`.
private func newsBubbleCutMessage(_ message: EngineMessage, cutLength: Int, showMore: String) -> EngineMessage {
    let text = message.text as NSString
    let kept = text.substring(to: min(cutLength, text.length)) + "…\n"
    let showMoreRange = (kept as NSString).length ..< (kept as NSString).length + (showMore as NSString).length
    var attributes = message.attributes
    let showMoreEntity = MessageTextEntity(range: showMoreRange, type: .TextUrl(url: newsBubbleShowMoreUrl))
    if let index = attributes.firstIndex(where: { $0 is TextEntitiesMessageAttribute }), let entities = (attributes[index] as? TextEntitiesMessageAttribute)?.entities {
        attributes[index] = TextEntitiesMessageAttribute(entities: newsCollapsedTextEntities(entities, text: text, length: cutLength) + [showMoreEntity])
    } else {
        attributes.append(TextEntitiesMessageAttribute(entities: [showMoreEntity]))
    }
    return EngineMessage(message._asMessage().withUpdatedText(kept + showMore).withUpdatedAttributes(attributes))
}

/// A Bubbles row's content (`NewsFeedDisplayMode.bubbles`): the post as its chat draws it, one chat message item
/// (`SharedAccountContext.makeChatMessageFeedBubbleItem`) at the row's left edge, so its tail and the room it keeps for
/// the run's avatar (`NewsBubbleAvatarAttachedItem`) are the chat's. The bubble shows the whole post, its media, status
/// line, reactions and comments button; the row draws nothing else of the post.
final class NewsBubblePostContentView: UIView {
    private let slot = NewsBubbleSlot()
    private var isRelayoutScheduled = false
    /// `newsCollapsedCut` of the post's text, measured again only when the text, its entities, the width, the font size
    /// or the face change (as Expanded's `collapsedCut`).
    private var cutCache: (id: EngineMessage.Id, text: String, entities: [MessageTextEntity], width: CGFloat, fontSize: CGFloat, serif: Bool, cut: (length: Int, hiddenHeight: CGFloat)?)?

    /// Whether the post is cut, with Show more at the end of its bubble's text.
    private(set) var hasShowMore = false
    /// How much taller the post grows on Show more (`NewsFeedPostComponent.textExpansionGrowth`).
    private(set) var textExpansionGrowth: CGFloat = 0.0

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
    /// The bubble's own context source, the one a chat's message menu lifts (`getMessageContextSourceNode`): the
    /// bubble alone, whatever its height, with the chat's handling of a message taller than the screen.
    var contextSourceNode: ContextExtractedContentContainingNode? {
        return (self.slot.itemNode as? ChatMessageItemView)?.getMessageContextSourceNode(stableId: nil)
    }

    func ownsGesture(_ gesture: TapLongTapOrDoubleTapGesture, at point: CGPoint) -> Bool {
        return self.slot.ownsGesture(gesture, at: point, in: self)
    }

    func transitionNode(id: EngineMessage.Id, media: EngineMedia) -> NewsGalleryTransition? {
        return self.slot.transitionNode(id: id, media: media)
    }

    private func collapsedCut(of message: EngineMessage, presentationData: PresentationData, width: CGFloat) -> (length: Int, hiddenHeight: CGFloat)? {
        let entities = message.attributes.compactMap({ $0 as? TextEntitiesMessageAttribute }).first?.entities ?? []
        let fontSize = presentationData.chatFontSize.baseDisplaySize
        let serif = presentationData.chatBubbleCorners.serifMessageText
        if let cache = self.cutCache, cache.id == message.id, cache.text == message.text, cache.entities == entities, cache.width == width, cache.fontSize == fontSize, cache.serif == serif {
            return cache.cut
        }
        let cut = newsCollapsedCut(message, presentationData: presentationData, width: width)
        self.cutCache = (message.id, message.text, entities, width, fontSize, serif, cut)
        return cut
    }

    /// Lays the bubble out at the row's width and returns the row's height (`newsBubbleRowHeight`).
    func update(component: NewsFeedPostComponent, content: NewsFeedPostExpandedContent, width: CGFloat, synchronousLoad: Bool) -> CGFloat {
        let context = component.context
        // A sponsored post's ad attribute goes, as in Expanded: with it the chat draws its own ad instead of the post.
        // The reactions and the comments thread stay: the bubble draws them as in the chat.
        var messages = component.messages.map { message -> EngineMessage in
            guard message.adAttribute != nil else {
                return message
            }
            return EngineMessage(message._asMessage().withUpdatedAttributes(message.attributes.filter { !($0 is AdMessageAttribute) }))
        }
        // A long post is cut to its first lines until Show more, as in Expanded (`newsCollapsedCut`, the same limit),
        // at the bubble's text width; Show more ends the bubble's text.
        var cut: (length: Int, hiddenHeight: CGFloat)?
        if !content.isTextExpanded, let textIndex = messages.firstIndex(where: { !$0.text.isEmpty }) {
            cut = self.collapsedCut(of: messages[textIndex], presentationData: content.presentationData, width: newsBubbleTextWidth(width: width))
            if let cut {
                messages[textIndex] = newsBubbleCutMessage(messages[textIndex], cutLength: cut.length, showMore: component.strings.News_ShowMore)
            }
        }
        self.hasShowMore = cut != nil
        self.textExpansionGrowth = cut?.hiddenHeight ?? 0.0
        guard !messages.isEmpty else {
            self.slot.hide()
            return newsBubbleRowHeight(contentBottom: 0.0)
        }
        let actions = ChatMessageFeedItemActions(openUrl: { url in
            if url == newsBubbleShowMoreUrl {
                content.toggleTextExpanded()
                return
            }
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
        }, textSelection: content.textSelection, searchTextHighlight: component.searchQuery, toggleReaction: content.toggleReaction, openComments: content.openComments, openStarsReaction: content.openStarsReaction, openHashtag: content.openHashtag)
        let item = context.sharedContext.makeChatMessageFeedBubbleItem(context: context, messages: messages, presentationData: content.presentationData, accountPeer: content.accountPeer, availableReactions: content.availableReactions, backgroundNode: content.wallpaperNode, actions: actions)
        self.slot.update(item: item, width: width, synchronousLoad: synchronousLoad)
        self.slot.setTextSelectionAvailable(content.textSelection != nil)
        let contentBottom = self.slot.place(origin: CGPoint())
        return newsBubbleRowHeight(contentBottom: contentBottom)
    }
}
