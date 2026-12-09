import XCTest
@testable import NewsFeedSupport

final class NewsBubblePostLayoutTests: XCTestCase {
    func testRowEndsTheSpacingUnderTheBubble() {
        XCTAssertEqual(newsBubbleRowHeight(contentBottom: 120.0), 126.0)
        // A fractional bubble bottom rounds the row up, so the next bubble never overlaps it.
        XCTAssertEqual(newsBubbleRowHeight(contentBottom: 120.4), 127.0)
    }

    func testShortBubbleRowIsAsTallAsTheAvatar() {
        // A one-line bubble is shorter than the chat's avatar: the run's avatar must not reach above its row.
        XCTAssertEqual(newsBubbleRowHeight(contentBottom: 20.0), NewsBubblePostMetrics.avatarSize + NewsBubblePostMetrics.bottomSpacing)
    }

    func testAvatarStandsOnTheLastBubble() {
        // The attachment sits at the run's bottom: its avatar's bottom is the bubble's bottom, the spacing under it.
        let height = newsBubbleAvatarAttachmentHeight()
        let frame = newsBubbleAvatarFrame()
        XCTAssertEqual(height - frame.maxY, NewsBubblePostMetrics.bottomSpacing)
        XCTAssertEqual(frame.minX, 7.0)
        XCTAssertEqual(frame.width, 34.0)
    }

    func testTextWidthIsTheChats() {
        // 402 pt (iPhone 18 Pro): a link-preview post's bubble on screen draws its text about 321 pt wide.
        XCTAssertEqual(newsBubbleTextWidth(width: 402.0), 324.0)
        XCTAssertEqual(newsBubbleTextWidth(width: 375.0), 297.0)
    }
}
