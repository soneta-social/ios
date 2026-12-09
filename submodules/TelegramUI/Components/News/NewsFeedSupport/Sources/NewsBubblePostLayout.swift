import Foundation
import CoreGraphics

/// A Bubbles row's measures (`NewsFeedDisplayMode.bubbles`): a channel post as its chat draws it, a bubble with its
/// tail beside the channel's avatar, which floats at the bottom of a run of the channel's posts as a group chat's gutter
/// avatar does. The bubble keeps room for the avatar itself (`ChatMessageItemAssociatedData.isFeedBubble`); the avatar's
/// size and inset are the chat's (`chatMessageAvatarHeaderSize`, `chatMessageAvatarHeaderInset`).
public enum NewsBubblePostMetrics {
    public static let avatarSize: CGFloat = 34.0
    public static let avatarInset: CGFloat = 7.0
    /// Between a post's bubble (with what it draws under it: an inline keyboard) and the next post's. The row ends this
    /// far under the bubble, and the run's avatar stands on the bubble's bottom.
    public static let bottomSpacing: CGFloat = 6.0
    /// Above the first post, under the header: a feed starts as far from the header as the chat's first message from
    /// its top.
    public static let topSpacing: CGFloat = 4.0
}

/// A sponsored post's card in Bubbles (`NewsFeedPostComponent.drawsBubbleCard`): its Expanded row grows this much at
/// the bottom, so its content ends 8 pt + this − the spacing above the card's foot.
public enum NewsBubbleCardMetrics {
    public static let extraBottomInset: CGFloat = 8.0
}

/// The widest a Bubbles post's text is laid out at, in a row `width` wide: the chat's for a broadcast channel's post,
/// whose bubble may take the full width (`allowFullWidth` in `ChatMessageBubbleItemNode`), with the feed's share button
/// hidden (`hidesShareButton`: 3 pt off instead of 45), less 3 pt edge insets three times, the 6 pt content inset and
/// the 38 pt avatar inset; then the text's 11 pt insets each side (`ChatMessageTextBubbleContentNode`). A long post is
/// cut at this width (`NewsBubblePostContentView`), so its cut ends where the bubble wraps it.
public func newsBubbleTextWidth(width: CGFloat) -> CGFloat {
    let content = floor(width - 3.0 - 3.0 * 3.0 - 6.0 - 38.0)
    return max(1.0, content - 22.0)
}

/// The row's height: the bubble item's content bottom (`ChatMessageItemView.contentBottom()`, the buttons under the
/// bubble included) and the spacing under it. Never less than the avatar needs, so a run's avatar on the last row never
/// reaches above a short single-line bubble's row.
public func newsBubbleRowHeight(contentBottom: CGFloat) -> CGFloat {
    let metrics = NewsBubblePostMetrics.self
    return ceil(max(contentBottom, metrics.avatarSize) + metrics.bottomSpacing)
}

/// The run's avatar in its bottom attachment (`CoreListAttachmentEdge.bottom`): its bottom on the last bubble's bottom,
/// the attachment as tall as the avatar and the spacing under the bubble.
public func newsBubbleAvatarAttachmentHeight() -> CGFloat {
    let metrics = NewsBubblePostMetrics.self
    return metrics.avatarSize + metrics.bottomSpacing
}

public func newsBubbleAvatarFrame() -> CGRect {
    let metrics = NewsBubblePostMetrics.self
    return CGRect(x: metrics.avatarInset, y: 0.0, width: metrics.avatarSize, height: metrics.avatarSize)
}
