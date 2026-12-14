import Foundation

/// When the News feed folds the tab bar to its circle (iOS 26's minimize on scroll down, as FeedPrototype's tab bar
/// does): scrolled down by `travel` from the highest point since the bar was last whole, it folds; scrolled up by
/// `travel` from the lowest point since it folded, or back near the top, it unfolds.
public struct NewsTabBarMinimize: Equatable {
    public static let travel: CGFloat = 24.0
    /// Within this of the list's top the bar is always whole.
    public static let topZone: CGFloat = 80.0

    public private(set) var isMinimized = false
    private var anchor: CGFloat?

    public init() {
    }

    /// The list's offset (0 at its top, growing downward); returns whether the bar is folded now.
    public mutating func update(offset: CGFloat) -> Bool {
        return self.update(position: offset, isNearTop: offset <= NewsTabBarMinimize.topZone)
    }

    /// `position` grows as the content scrolls down, from any origin (deep in a feed its top row is not loaded and
    /// the offset from the top is unknown); `isNearTop` is whether the list is within `topZone` of its top.
    public mutating func update(position: CGFloat, isNearTop: Bool) -> Bool {
        guard let anchor = self.anchor else {
            self.anchor = position
            self.isMinimized = false
            return self.isMinimized
        }
        if isNearTop {
            self.isMinimized = false
            self.anchor = position
        } else if self.isMinimized {
            if position < anchor - NewsTabBarMinimize.travel {
                self.isMinimized = false
                self.anchor = position
            } else {
                self.anchor = max(anchor, position)
            }
        } else {
            if position > anchor + NewsTabBarMinimize.travel {
                self.isMinimized = true
                self.anchor = position
            } else {
                self.anchor = min(anchor, position)
            }
        }
        return self.isMinimized
    }

    /// The bar was made whole from elsewhere (a tap on its circle, another tab): the next scroll down folds it again.
    public mutating func reset() {
        self.isMinimized = false
        self.anchor = nil
    }
}
