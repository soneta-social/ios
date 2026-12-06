import Foundation
import UIKit
import ComponentFlow
import CoreList
import AccountContext
import TelegramCore
import TelegramPresentationData
import AvatarComponent
import NewsFeedSupport

/// A Bubbles row's avatar as a CoreList run attachment, as a group chat's gutter avatar: one avatar for a run of
/// adjacent posts from the same channel, at the run's bottom beside its last bubble's tail, floating at the bottom of
/// the display area while the run is on screen (`.bottom`, `isFloating`). Keyed by the channel, as the expanded rows'
/// `NewsFloatingAvatarAttachedItem`; the two are never published together (one per mode), so their runs never meet.
/// The bubble keeps room for it (`ChatMessageItemAssociatedData.isFeedBubble`).
public final class NewsBubbleAvatarAttachedItem: CoreListAttachedItem {
    let context: AccountContext
    let theme: PresentationTheme
    let peer: EnginePeer
    let loading: NewsFeedRowLoading

    public init(context: AccountContext, theme: PresentationTheme, peer: EnginePeer, loading: NewsFeedRowLoading) {
        self.context = context
        self.theme = theme
        self.peer = peer
        self.loading = loading
    }

    public var placement: CoreListAttachmentPlacement {
        return .overlay
    }

    public var edge: CoreListAttachmentEdge {
        return .bottom
    }

    public var isFloating: Bool {
        return true
    }

    public func view() -> UIView & CoreListAttachedItemView {
        return NewsBubbleAvatarView(item: self)
    }

    public func isEqual(to other: CoreListAttachedItem) -> Bool {
        guard let other = other as? NewsBubbleAvatarAttachedItem else {
            return false
        }
        return other.peer == self.peer && other.theme === self.theme
    }

    public func apply(to view: UIView & CoreListAttachedItemView, transition: CoreListTransition) {
        (view as? NewsBubbleAvatarView)?.setItem(self)
    }
}

/// The avatar at the chat's gutter position, its bottom on the run's last bubble (`newsBubbleAvatarAttachmentHeight`).
/// It takes no touches: the row under it does.
final class NewsBubbleAvatarView: UIView, CoreListAttachedItemView {
    private var item: NewsBubbleAvatarAttachedItem
    private let avatar = ComponentView<Empty>()

    var onContentDidChange: ((Bool) -> Void)?

    init(item: NewsBubbleAvatarAttachedItem) {
        self.item = item
        super.init(frame: CGRect())
        self.isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        return false
    }

    func setItem(_ item: NewsBubbleAvatarAttachedItem) {
        self.item = item
        let _ = self.update(width: self.bounds.width, transition: .immediate)
    }

    func update(width: CGFloat, transition: CoreListTransition) -> CGFloat {
        let frame = newsBubbleAvatarFrame()
        let _ = self.avatar.update(
            transition: .immediate,
            component: AnyComponent(AvatarComponent(context: self.item.context, theme: self.item.theme, peer: self.item.peer, size: frame.size, synchronousLoad: self.item.loading.isSynchronous)),
            environment: {},
            containerSize: frame.size
        )
        if let avatarView = self.avatar.view {
            if avatarView.superview == nil {
                self.addSubview(avatarView)
            }
            avatarView.frame = frame
        }
        return newsBubbleAvatarAttachmentHeight()
    }
}
