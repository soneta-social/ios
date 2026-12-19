import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import AccountContext
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import ContextUI
import SearchUI
import ChatListHeaderComponent
import UndoUI
import Pasteboard
import AdsInfoScreen
import AdsReportScreen
import NewsFeedComponents
import ReactionSelectionNode
import TopMessageReactions
import ChatMessageItemCommon
import EntityKeyboard
import AnimationCache
import MultiAnimationRenderer
import ReadLaterUI

/// The News tab: For you and Added feeds under the chat list's header and search.
public final class NewsScreen: ViewController {
    private let context: AccountContext
    private var presentationData: PresentationData
    private var presentationDataDisposable: Disposable?

    private let _ready = Promise<Bool>()
    /// The page News opens on has what it starts with (`NewsScreenNode.ready`): a tab switch waits for it, so a cached
    /// feed is there in News's first frame instead of a frame or two after a blank list.
    override public var ready: Promise<Bool> {
        return self._ready
    }

    /// News draws its own header (no Display bar); its top row takes part in navigation transitions as a bar.
    override public var navigationBarTransitionSource: NavigationBarTransitionSource? {
        guard self.isNodeLoaded else {
            return nil
        }
        return self.newsNode.headerView
    }

    private var newsNode: NewsScreenNode {
        return self.displayNode as! NewsScreenNode
    }

    /// The tab bar's swipe between tabs takes the feeds' horizontal swipes, both ways, but a For you row's edge zones and
    /// content with drags of its own (`NewsScreenNode.tabBarSwipeAllowedDirections`).
    override public func tabBarSwipeAllowedDirections(at point: CGPoint) -> InteractiveTransitionGestureRecognizerDirections {
        guard self.isNodeLoaded else {
            return []
        }
        return self.newsNode.tabBarSwipeAllowedDirections(at: self.view.convert(point, to: self.newsNode.view))
    }

    public let feedSource: EngineFeedSource

    public init(context: AccountContext, feedSource: EngineFeedSource) {
        self.feedSource = feedSource
        self.context = context
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }

        super.init(navigationBarPresentationData: nil)

        self.statusBar.statusBarStyle = self.presentationData.theme.rootController.statusBarStyle.style
        self.title = self.presentationData.strings.News_Title
        self.tabBarItem.title = self.presentationData.strings.News_Title
        // A long press on the tab shows the "…" menu.
        self.tabBarItemContextActionType = .always
        let icon = UIImage(bundleImageName: "Chat List/Tabs/IconNews")?.withRenderingMode(.alwaysTemplate)
        self.tabBarItem.image = icon
        self.tabBarItem.selectedImage = icon
        if !self.presentationData.reduceMotion {
            self.tabBarItem.animationName = "TabNews"
            self.tabBarItem.animationOffset = CGPoint(x: 0.0, y: UIScreenPixel)
        }

        self.scrollToTop = { [weak self] in
            guard let self, self.isNodeLoaded else {
                return
            }
            self.newsNode.scrollToTop()
        }

        self.presentationDataDisposable = (context.sharedContext.presentationData
        |> deliverOnMainQueue).start(next: { [weak self] presentationData in
            guard let self else {
                return
            }
            if presentationData.theme !== self.presentationData.theme || presentationData.strings !== self.presentationData.strings {
                self.presentationData = presentationData
                self.statusBar.statusBarStyle = presentationData.theme.rootController.statusBarStyle.style
                self.title = presentationData.strings.News_Title
                self.tabBarItem.title = presentationData.strings.News_Title
                if self.isNodeLoaded {
                    self.newsNode.updatePresentationData(presentationData)
                }
            }
        })
    }

    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.presentationDataDisposable?.dispose()
    }

    override public func loadDisplayNode() {
        self.displayNode = NewsScreenNode(context: self.context, controller: self)
        self.newsNode.requestActivateSearch = { [weak self] in
            self?.activateSearch()
        }
        self.newsNode.requestDeactivateSearch = { [weak self] in
            self?.deactivateSearch(animated: true)
        }
        self.newsNode.openPostMenu = { [weak self] row, gesture, menu in
            self?.openPostMenu(row: row, gesture: gesture, menu: menu)
        }
        self.newsNode.openAdMenu = { [weak self] source, menu in
            self?.openAdMenu(source: source, menu: menu)
        }
        // Capped: the tab bar waits on `ready` with no limit of its own, and a cache read queued behind a long database
        // write must not hold the tap.
        self._ready.set(self.newsNode.ready
        |> filter { $0 }
        |> take(1)
        |> timeout(0.5, queue: .mainQueue(), alternate: .single(true)))
        self.displayNodeDidLoad()
    }

    override public func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        self.newsNode.containerLayoutUpdated(layout, navigationBarHeight: self.cleanNavigationHeight, transition: transition)
    }

    /// In the window (between viewDidAppear and viewDidDisappear).
    private var isAppeared = false
    /// The post's or ad's context menu while it is open: its card's selection closes it to share or translate.
    private weak var currentPostMenu: ContextController?
    /// The node was told it appeared (`didAppear`), and is told once it disappears.
    private var nodeAppeared = false

    override public func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.isAppeared = true
        self.appearNodeIfShown()
    }

    override public func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        self.isAppeared = false
        if self.nodeAppeared {
            self.nodeAppeared = false
            self.newsNode.didDisappear()
        }
    }

    /// News shows as itself once it is the selected tab. Beside the selected tab, as a swipe between tabs brings it in,
    /// it appears at the swipe's start while still mostly off screen: its reads, open refresh and feed events wait for
    /// the swipe to commit to it (`inFocusUpdated`), and a swipe that only peeks at it never starts them.
    private func appearNodeIfShown() {
        guard self.isAppeared, !self.nodeAppeared, self.isNodeLoaded else {
            return
        }
        if let tabBarController = self.parent as? TabBarController, tabBarController.currentController !== self {
            return
        }
        self.nodeAppeared = true
        self.newsNode.didAppear()
    }

    /// News is no longer the selected tab (`TabBarControllerImpl` takes it out): a timed action ends now.
    override public func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil && self.isNodeLoaded {
            self.newsNode.leftTab()
        }
    }

    /// The tab bar's focus (`TabBarControllerImpl`): out of it while the media viewer or the in-app browser covers News.
    override public func inFocusUpdated(isInFocus: Bool) {
        super.inFocusUpdated(isInFocus: isInFocus)
        if self.isNodeLoaded {
            // A swipe between tabs that committed to News makes it the selected tab here.
            self.appearNodeIfShown()
            self.newsNode.setCovered(!isInFocus)
        }
    }

    private func searchContentNode() -> NavigationBarSearchContentNode? {
        return self.newsNode.headerView.searchContentNode
    }

    private func activateSearch() {
        self.newsNode.activateSearch(placeholderNode: self.searchContentNode()?.placeholderNode)
        (self.parent as? TabBarController)?.updateIsTabBarHidden(true, transition: .animated(duration: 0.5, curve: .spring))
        self.requestLayout(transition: .animated(duration: 0.5, curve: .spring))
    }

    private func deactivateSearch(animated: Bool) {
        self.newsNode.deactivateSearch(placeholderNode: self.searchContentNode()?.placeholderNode, animated: animated)
        (self.parent as? TabBarController)?.updateIsTabBarHidden(false, transition: .animated(duration: 0.5, curve: .spring))
        self.requestLayout(transition: .animated(duration: 0.5, curve: .spring))
    }

    /// The "…" menu, on a long press of the tab bar's item: the header shows only the Compact / Expanded switch.
    override public func tabBarItemContextAction(sourceView: ContextExtractedContentContainingView, gesture: ContextGesture) {
        let contextController = makeContextController(presentationData: self.presentationData, source: .reference(NewsTabBarContextReferenceContentSource(controller: self, sourceView: sourceView)), items: .single(ContextController.Items(content: .list(self.moreMenuItems()))), recognizer: nil, gesture: gesture)
        self.context.sharedContext.mainWindow?.presentInGlobalOverlay(contextController)
    }

    /// A post row's context menu (the design of 2026-11-27): For you's Interesting and Not Interested side by side, then
    /// Share; Added's, Share only. Over the post's preview: a compact row's channel chat at the post, an expanded row's
    /// card.
    private func openPostMenu(row: NewsFeedPostComponent.View, gesture: ContextGesture, menu: NewsPostMenu) {
        if case let .lifted(message, sourceNode) = menu.preview {
            self.openLiftedPostMenu(row: row, gesture: gesture, menu: menu, message: message, sourceNode: sourceNode)
            return
        }
        let strings = self.presentationData.strings
        var items: [ContextMenuItem] = []
        if menu.hasFeedbackActions {
            items.append(.custom(NewsVoteContextItem(interestingTitle: strings.News_Swipe_Interesting, notInterestedTitle: strings.News_Swipe_NotInterested, interesting: {
                menu.interesting()
            }, notInterested: {
                // Feed2 Motion.afterMenu: the menu closes first.
                Queue.mainQueue().after(0.25, {
                    menu.notInterested()
                })
            }), false))
            items.append(.separator)
        }
        items.append(.action(ContextMenuActionItem(text: strings.Conversation_ContextMenuShare, icon: { theme in
            return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Forward"), color: theme.contextMenu.primaryColor)
        }, action: { _, f in
            f(.default)
            Queue.mainQueue().after(0.25, {
                menu.share()
            })
        })))
        if let item = self.readLaterMenuItem(menu: menu) {
            items.append(item)
        }

        let navigationController = self.navigationController as? NavigationController
        let source: ContextContentSource
        let previewChatController: ChatController?
        let previewCardController: NewsPostPreviewController?
        var dismissPreviewingImpl: ((Bool) -> (() -> Void))?
        switch menu.preview {
        case let .chat(peer, messageId):
            // The chat list's preview of a search result: the chat at the message, read nothing until opened.
            let chatController = self.context.sharedContext.makeChatController(context: self.context, chatLocation: .peer(id: peer.id), subject: .message(id: .id(messageId), highlight: nil, timecode: nil, setupReply: false), botStart: nil, mode: .standard(.previewing), params: nil)
            chatController.customNavigationController = navigationController
            chatController.canReadHistory.set(false)
            chatController.dismissPreviewing = { animateIn in
                return dismissPreviewingImpl?(animateIn) ?? {}
            }
            previewChatController = chatController
            previewCardController = nil
            source = .controller(NewsPostPreviewContentSource(controller: chatController, sourceView: row, navigationController: navigationController, passthroughTouches: true))
        case let .card(component):
            previewChatController = nil
            let cardController = NewsPostPreviewController(component: component, maxHeight: self.previewCardMaxHeight(menuHeight: menu.hasFeedbackActions ? 144.0 : 50.0))
            if let cardRead = menu.cardRead {
                cardController.onScroll = { geometry in
                    cardRead.update(geometry)
                }
                cardController.onUserActivity = {
                    cardRead.userActivity()
                }
            }
            previewCardController = cardController
            // The card takes touches: it scrolls, and its text can be selected.
            source = .controller(NewsPostPreviewContentSource(controller: cardController, sourceView: row, navigationController: navigationController, passthroughTouches: true))
        case .lifted:
            // `openLiftedPostMenu`, above.
            return
        }
        let contextController = makeContextController(presentationData: self.presentationData, source: source, items: .single(ContextController.Items(content: .list(items))), recognizer: nil, gesture: gesture)
        self.currentPostMenu = contextController
        // The row's press handed its avatar over for the press; no lifted content comes back to end it. The card's read
        // ends: the list reads its rows again, and the card, still animating out, reports nothing more.
        contextController.dismissed = { [weak row, weak previewCardController] in
            previewCardController?.onScroll = nil
            previewCardController?.onUserActivity = nil
            menu.cardRead?.update(nil)
            row?.contextMenuEnded()
        }
        dismissPreviewingImpl = { [weak self, weak contextController] animateIn in
            guard let self, let contextController else {
                return {}
            }
            if animateIn {
                // The preview tapped: the chat opens from it, and reads as any chat opened does.
                menu.openedFromPreview()
                previewChatController?.canReadHistory.set(true)
                contextController.statusBar.statusBarStyle = .Ignore
                contextController.animateDismissalIfNeeded()
                self.present(contextController, in: .window(.root))
                return {
                    contextController.dismissNow()
                }
            } else {
                contextController.dismiss()
            }
            return {}
        }
        self.presentInGlobalOverlay(contextController)
    }

    /// A bubble's menu in Bubbles (2026-12-09), as a channel's message menu: the bubble lifted in place over the blur,
    /// the reactions the channel allows above it, and below For you's Interesting and Not Interested, then Copy, Copy
    /// Link, Translate and Forward (the post's Share). Opens once the reactions are read, as the chat's does.
    private func openLiftedPostMenu(row: NewsFeedPostComponent.View, gesture: ContextGesture, menu: NewsPostMenu, message: EngineMessage, sourceNode: ContextExtractedContentContainingNode) {
        let context = self.context
        let strings = self.presentationData.strings
        var items: [ContextMenuItem] = []
        if menu.hasFeedbackActions {
            items.append(.custom(NewsVoteContextItem(interestingTitle: strings.News_Swipe_Interesting, notInterestedTitle: strings.News_Swipe_NotInterested, interesting: {
                menu.interesting()
            }, notInterested: {
                Queue.mainQueue().after(0.25, {
                    menu.notInterested()
                })
            }), false))
            items.append(.separator)
        }
        let isCopyProtected = message._asMessage().isCopyProtected()
        if !message.text.isEmpty && !isCopyProtected {
            items.append(.action(ContextMenuActionItem(text: strings.Conversation_ContextMenuCopy, icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Copy"), color: theme.contextMenu.primaryColor)
            }, action: { [weak self] _, f in
                f(.default)
                storeMessageTextInPasteboard(message.text, entities: message.textEntitiesAttribute?.entities)
                Queue.mainQueue().after(0.2, {
                    self?.presentToast(.copy(text: strings.Conversation_MessageCopied))
                })
            })))
        }
        if case let .channel(channel) = message.peers[message.id.peerId].flatMap(EnginePeer.init), channel.addressName != nil, !isCopyProtected {
            items.append(.action(ContextMenuActionItem(text: strings.Conversation_ContextMenuCopyLink, icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Link"), color: theme.contextMenu.primaryColor)
            }, action: { [weak self] _, f in
                f(.default)
                let _ = (context.engine.messages.exportMessageLink(peerId: message.id.peerId, messageId: message.id)
                |> deliverOnMainQueue).startStandalone(next: { link in
                    guard let link else {
                        return
                    }
                    UIPasteboard.general.string = link
                    self?.presentToast(.linkCopied(title: nil, text: strings.Conversation_LinkCopied))
                })
            })))
        }
        if let translate = menu.translate {
            items.append(.action(ContextMenuActionItem(text: strings.Conversation_ContextMenuTranslate, icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Translate"), color: theme.contextMenu.primaryColor)
            }, action: { _, f in
                f(.default)
                Queue.mainQueue().after(0.25, {
                    translate()
                })
            })))
        }
        if let item = self.readLaterMenuItem(menu: menu) {
            items.append(item)
        }
        items.append(.action(ContextMenuActionItem(text: strings.Conversation_ContextMenuForward, icon: { theme in
            return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Forward"), color: theme.contextMenu.primaryColor)
        }, action: { _, f in
            f(.default)
            Queue.mainQueue().after(0.25, {
                menu.share()
            })
        })))
        // Report, as a channel's message menu has it for a reader: not for a channel the user runs (the chat's
        // `.report` option leaves it out there too). The menu goes first, then the report's sheet, as in the chat.
        var runsChannel = false
        if case let .channel(channel) = message.peers[message.id.peerId].flatMap(EnginePeer.init) {
            runsChannel = channel.flags.contains(.isCreator) || channel.adminRights != nil
        }
        if !runsChannel {
            let reportedIds = menu.messageIds.isEmpty ? [message.id] : menu.messageIds
            items.append(.action(ContextMenuActionItem(text: strings.Conversation_ContextMenuReport, icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Report"), color: theme.contextMenu.primaryColor)
            }, action: { [weak self] controller, _ in
                controller?.dismiss(completion: {
                    guard let self else {
                        return
                    }
                    context.sharedContext.makeContentReportScreen(context: context, subject: .messages(reportedIds), forceDark: false, present: { [weak self] reportController in
                        self?.push(reportController)
                    }, completion: {}, requestSelectMessages: nil)
                })
            })))
        }

        let rawMessage = message._asMessage()
        // The channel's own choice of reactions is in its full info, which a channel never opened has not loaded: read
        // without it, the reactions would be every default one, and those the channel does not allow fail. It is
        // loaded first (once; at most 2 s, then the menu opens with what there is).
        let reactionSettingsLoaded: Signal<Void, NoError> = context.engine.data.get(TelegramEngine.EngineData.Item.Peer.ReactionSettings(id: message.id.peerId))
        |> mapToSignal { reactionSettings -> Signal<Void, NoError> in
            if case .known = reactionSettings {
                return .single(Void())
            }
            return context.engine.peers.fetchAndUpdateCachedPeerData(peerId: message.id.peerId)
            |> take(1)
            |> map { _ -> Void in
                return Void()
            }
            |> timeout(2.0, queue: Queue.mainQueue(), alternate: .single(Void()))
        }
        let _ = (reactionSettingsLoaded
        |> mapToSignal { _ in
            return combineLatest(
                peerMessageAllowedReactions(context: context, message: rawMessage),
                topMessageReactions(context: context, message: rawMessage, subPeerId: nil)
            )
        }
        |> take(1)
        |> deliverOnMainQueue).startStandalone(next: { [weak self, weak row] allowedReactions, topReactions in
            guard let self, let row else {
                return
            }
            var reactionItems: [ReactionContextItem] = []
            if canAddMessageReactions(message: message), allowedReactions.allowedReactions != nil {
                reactionItems = topReactions.map { ReactionContextItem.reaction(item: $0, icon: .none) }
            }
            var selectedReactions = Set<MessageReaction.Reaction>()
            for reaction in message.effectiveReactions(isTags: false) ?? [] where reaction.isSelected {
                if case .stars = reaction.value {
                    continue
                }
                selectedReactions.insert(reaction.value)
            }
            // A channel allowing more than the panel shows: the panel expands to all of them, as the chat's does.
            var getEmojiContent: ((AnimationCache, MultiAnimationRenderer) -> Signal<EmojiPagerContentComponent, NoError>)?
            let topReactionItems: [EmojiComponentReactionItem] = reactionItems.compactMap { item in
                if case let .reaction(reaction, _) = item {
                    return EmojiComponentReactionItem(reaction: reaction.reaction.rawValue, file: reaction.stillAnimation)
                }
                return nil
            }
            if topReactionItems.count > 16 {
                getEmojiContent = { animationCache, animationRenderer in
                    return EmojiPagerContentComponent.emojiInputData(
                        context: context,
                        animationCache: animationCache,
                        animationRenderer: animationRenderer,
                        isStandalone: false,
                        subject: .reaction(onlyTop: true),
                        hasTrending: false,
                        topReactionItems: topReactionItems,
                        areUnicodeEmojiEnabled: false,
                        areCustomEmojiEnabled: false,
                        chatPeerId: message.id.peerId,
                        selectedItems: Set()
                    )
                }
            }
            let contextItems = ContextController.Items(content: .list(items), context: context, reactionItems: reactionItems, selectedReactionItems: selectedReactions, animationCache: context.animationCache, alwaysAllowPremiumReactions: true, getEmojiContent: getEmojiContent)
            let contextController = makeContextController(presentationData: self.presentationData, source: .extracted(NewsPostLiftedContentSource(sourceNode: sourceNode)), items: .single(contextItems), recognizer: nil, gesture: gesture)
            contextController.reactionSelected = { [weak contextController] updated, isLarge in
                let reaction = updated.reaction
                guard let contextController else {
                    menu.reactionSelected?(reaction, isLarge)
                    return
                }
                contextController.dismiss(completion: {
                    menu.reactionSelected?(reaction, isLarge)
                })
            }
            self.currentPostMenu = contextController
            contextController.dismissed = { [weak row] in
                row?.contextMenuEnded()
            }
            self.presentInGlobalOverlay(contextController)
        })
    }

    /// A sponsored post's menu (the design of 2026-11-27): Sponsor Info, then Copy, About This Ad and Report Ad, the
    /// chat's ad menu without Remove Ads. From the row, over the ad's card; from its "Ad ⋮", by the badge.
    private func openAdMenu(source menuSource: NewsFeedAdActions.MenuSource, menu: NewsAdMenu) {
        guard let attribute = menu.ad.attribute else {
            return
        }
        let context = self.context
        let presentationData = self.presentationData
        let strings = presentationData.strings
        let ad = menu.ad
        var items: [ContextMenuItem] = []
        if attribute.sponsorInfo != nil || attribute.additionalInfo != nil {
            items.append(.action(ContextMenuActionItem(text: strings.Chat_ContextMenu_AdSponsorInfo, icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Channels"), color: theme.contextMenu.primaryColor)
            }, action: { [weak self] c, _ in
                var subItems: [ContextMenuItem] = []
                subItems.append(.action(ContextMenuActionItem(text: strings.Common_Back, icon: { theme in
                    return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Back"), color: theme.contextMenu.primaryColor)
                }, iconPosition: .left, action: { c, _ in
                    c?.popItems()
                })))
                subItems.append(.separator)
                for info in [attribute.sponsorInfo, attribute.additionalInfo].compactMap({ $0 }) {
                    subItems.append(.action(ContextMenuActionItem(text: info, textLayout: .multiline, textFont: .custom(font: Font.regular(floor(presentationData.listsFontSize.baseDisplaySize * 0.8)), height: nil, verticalOffset: nil), icon: { _ in
                        return nil
                    }, action: { c, _ in
                        c?.dismiss(completion: {
                            UIPasteboard.general.string = info
                            self?.presentToast(.copy(text: strings.Chat_ContextMenu_AdSponsorInfoCopied))
                        })
                    })))
                }
                c?.pushItems(items: .single(ContextController.Items(content: .list(subItems))))
            })))
            items.append(.separator)
        }
        if !ad.message.text.isEmpty {
            items.append(.action(ContextMenuActionItem(text: strings.Conversation_ContextMenuCopy, icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Copy"), color: theme.contextMenu.primaryColor)
            }, action: { [weak self] _, f in
                f(.default)
                storeMessageTextInPasteboard(ad.message.text, entities: ad.message.textEntitiesAttribute?.entities)
                Queue.mainQueue().after(0.2, {
                    self?.presentToast(.copy(text: strings.Conversation_MessageCopied))
                })
            })))
        }
        items.append(.action(ContextMenuActionItem(text: strings.Chat_ContextMenu_AboutAd, icon: { theme in
            return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Info"), color: theme.contextMenu.primaryColor)
        }, action: { [weak self] _, f in
            f(.dismissWithoutContent)
            let controller = AdsInfoScreen(context: context, mode: .feed, message: ad.message)
            controller.removeAd = { _ in
                menu.remove()
            }
            (self?.navigationController as? NavigationController)?.pushViewController(controller)
        })))
        if attribute.canReport {
            items.append(.action(ContextMenuActionItem(text: strings.Chat_ContextMenu_ReportAd, icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Restrict"), color: theme.contextMenu.primaryColor)
            }, action: { [weak self] _, f in
                f(.default)
                if ad.isDebugFixture {
                    // No server knows the fixture's ad: it is taken as reported.
                    menu.remove()
                    self?.presentToast(.info(title: nil, text: strings.ReportAd_Reported, timeout: nil, customUndoText: nil))
                    return
                }
                let _ = (context.engine.messages.reportAdMessage(opaqueId: attribute.opaqueId, option: nil)
                |> deliverOnMainQueue).start(next: { [weak self] result in
                    switch result {
                    case let .options(title, options):
                        (self?.navigationController as? NavigationController)?.pushViewController(AdsReportScreen(context: context, opaqueId: attribute.opaqueId, title: title, options: options, completed: {
                            menu.remove()
                        }))
                    case .reported, .adsHidden:
                        menu.remove()
                    }
                })
            })))
        }

        let source: ContextContentSource
        let gesture: ContextGesture?
        let row: NewsFeedPostComponent.View?
        switch menuSource {
        case let .row(rowView, rowGesture):
            row = rowView
            gesture = rowGesture
            source = .controller(NewsPostPreviewContentSource(controller: NewsPostPreviewController(component: menu.card, maxHeight: self.previewCardMaxHeight(menuHeight: 50.0 * CGFloat(items.count))), sourceView: rowView, navigationController: self.navigationController as? NavigationController, passthroughTouches: true))
        case let .badge(view):
            row = nil
            gesture = nil
            source = .reference(NewsAdBadgeReferenceContentSource(sourceView: view))
        }
        let contextController = makeContextController(presentationData: presentationData, source: source, items: .single(ContextController.Items(content: .list(items))), recognizer: nil, gesture: gesture)
        self.currentPostMenu = contextController
        contextController.dismissed = { [weak row] in
            row?.contextMenuEnded()
        }
        self.presentInGlobalOverlay(contextController)
    }

    /// Closes the post's or ad's menu, if one is open, then runs `f`: a card's selection shares and translates over
    /// the feed, as a chat's does over the chat.
    func dismissPostMenu(then f: @escaping () -> Void) {
        if let menu = self.currentPostMenu {
            self.currentPostMenu = nil
            menu.dismiss(completion: f)
        } else {
            f()
        }
    }

    /// How tall a preview card may be above a menu about `menuHeight` tall: the context menu's room (the status bar and
    /// 8 pt above, 7 pt to the menu, 10 pt and the home indicator below), so a long post scrolls in its card rather
    /// than pushing its menu off the screen.
    private func previewCardMaxHeight(menuHeight: CGFloat) -> CGFloat {
        // The menu is laid out over the window, not this screen's layout (under the tab bar it has no top inset and the tab
        // bar's bottom one): the card 8 pt under the window's safe area, as the design has it, 10 pt (the glass menu's
        // spacing) to the menu, and the menu as far above the screen's foot as the context menu keeps it: 10 pt over the
        // on-screen navigation's height (the window layout's bottom inset, 20 pt on a phone with a home indicator).
        guard let window = self.view.window, let layout = self.currentlyAppliedLayout else {
            return 460.0
        }
        let isLandscape = layout.size.width > layout.size.height
        let top = window.safeAreaInsets.top + 8.0
        let bottom = 10.0 + (layout.deviceMetrics.onScreenNavigationHeight(inLandscape: isLandscape, systemOnScreenNavigationHeight: nil) ?? 0.0)
        return max(200.0, window.bounds.height - top - 10.0 - menuHeight - bottom)
    }

    /// Read Later's item (Soneta 1.3): keeps the post's text on this device, or takes it out.
    private func readLaterMenuItem(menu: NewsPostMenu) -> ContextMenuItem? {
        guard let message = menu.readLaterMessage else {
            return nil
        }
        let context = self.context
        return .action(ContextMenuActionItem(text: readLaterMenuTitle(context: context, message: message, strings: self.presentationData.strings), icon: { theme in
            return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/ReadingList"), color: theme.contextMenu.primaryColor)
        }, action: { [weak self] _, f in
            f(.default)
            let content = readLaterToggle(context: context, message: message)
            Queue.mainQueue().after(0.2, {
                self?.presentToast(content)
            })
        }))
    }

    /// Read Later's list, from the "…" menu (the tab bar item's long press), where Android's News has it too: the
    /// header's row has no room for a second button beside the tabs.
    func openReadLater() {
        // The menu is the tab bar item's, which shows over any tab: a tab that is not selected is not the tab bar's
        // child and has no navigation controller, so the list goes on the root one.
        let navigationController = (self.navigationController as? NavigationController) ?? (self.context.sharedContext.mainWindow?.viewController as? NavigationController)
        navigationController?.pushViewController(readLaterListScreen(context: self.context))
    }

    private func presentToast(_ content: UndoOverlayContent) {
        self.present(UndoOverlayController(presentationData: self.presentationData, content: content, elevatedLayout: false, action: { _ in
            return false
        }), in: .window(.root))
    }

    /// The "…" menu's items: Reload, Mark all as read, Read Later, and the Compact / Expanded choice.
    private func moreMenuItems() -> [ContextMenuItem] {
        let strings = self.presentationData.strings
        let displayMode = self.newsNode.displayMode
        var items: [ContextMenuItem] = [
            .action(ContextMenuActionItem(text: strings.News_ReloadFeed, icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Reload"), color: theme.contextMenu.primaryColor)
            }, action: { [weak self] _, f in
                f(.default)
                // Feed2 Motion.afterMenu: the menu closes first.
                Queue.mainQueue().after(0.25, {
                    self?.newsNode.reloadFeed()
                })
            })),
            .action(ContextMenuActionItem(text: strings.News_MarkAllAsRead, icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/ReadAll"), color: theme.contextMenu.primaryColor)
            }, action: { [weak self] _, f in
                f(.default)
                self?.newsNode.markAllAsRead()
            })),
            .action(ContextMenuActionItem(text: strings.ReadLater_Title, icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/ReadingList"), color: theme.contextMenu.primaryColor)
            }, action: { [weak self] _, f in
                f(.default)
                self?.openReadLater()
            })),
            .separator
        ]
        // Compact or expanded posts, Expanded being Bubbles (the old Expanded is not offered since 2026-12-09): the size
        // icon on the left (`iconPosition: .left`), the current one checked on the right, where the item draws its
        // `additionalLeftIcon` despite the name (the rich-text editor's list items).
        for (mode, title, iconName) in [(NewsFeedDisplayMode.compact, strings.News_Display_Compact, "Chat/Context Menu/MediaSizeCollapse"), (NewsFeedDisplayMode.bubbles, strings.News_Display_Expanded, "Chat/Context Menu/MediaSizeExpand")] {
            items.append(.action(ContextMenuActionItem(text: title, icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: iconName), color: theme.contextMenu.primaryColor)
            }, additionalLeftIcon: { theme in
                return displayMode == mode ? generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Check"), color: theme.contextMenu.primaryColor) : UIImage()
            }, iconPosition: .left, action: { [weak self] _, f in
                f(.default)
                // The rows morph once the menu is on its way out, so the two motions do not compete.
                Queue.mainQueue().after(0.25, {
                    self?.newsNode.setDisplayMode(mode)
                })
            })))
        }
        return items
    }
}

/// A bubble's menu lifts the bubble out of the list in place, over the blurred screen, as a chat's message menu does.
private final class NewsPostLiftedContentSource: ContextExtractedContentSource {
    let keepInPlace: Bool = false
    let ignoreContentTouches: Bool = true
    let blurBackground: Bool = true

    private weak var sourceNode: ContextExtractedContentContainingNode?

    init(sourceNode: ContextExtractedContentContainingNode) {
        self.sourceNode = sourceNode
    }

    func takeView() -> ContextControllerTakeViewInfo? {
        guard let sourceNode = self.sourceNode else {
            return nil
        }
        return ContextControllerTakeViewInfo(containingItem: .node(sourceNode), contentAreaInScreenSpace: mainWindowScreenBounds)
    }

    func putBack() -> ContextControllerPutBackViewInfo? {
        return ContextControllerPutBackViewInfo(contentAreaInScreenSpace: mainWindowScreenBounds)
    }
}

/// The tab bar item's menu stays by the item.
private final class NewsTabBarContextReferenceContentSource: ContextReferenceContentSource {
    let keepInPlace: Bool = true

    private let controller: ViewController
    private let sourceView: ContextExtractedContentContainingView

    init(controller: ViewController, sourceView: ContextExtractedContentContainingView) {
        self.controller = controller
        self.sourceView = sourceView
    }

    func transitionInfo() -> ContextControllerReferenceViewInfo? {
        return ContextControllerReferenceViewInfo(referenceView: self.sourceView.contentView, contentAreaInScreenSpace: mainWindowScreenBounds, actionsPosition: .top)
    }
}
