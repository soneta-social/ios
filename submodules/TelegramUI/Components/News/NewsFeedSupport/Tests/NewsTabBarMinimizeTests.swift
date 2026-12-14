import XCTest
import NewsFeedSupport

final class NewsTabBarMinimizeTests: XCTestCase {
    func testFoldsOnScrollDownAndUnfoldsOnScrollUp() {
        var model = NewsTabBarMinimize()
        XCTAssertFalse(model.update(offset: 0))
        XCTAssertFalse(model.update(offset: 60))
        // Past the top zone, more than 24 pt below the last point: folds.
        XCTAssertFalse(model.update(offset: 80))
        XCTAssertFalse(model.update(offset: 100))
        XCTAssertTrue(model.update(offset: 130))
        XCTAssertTrue(model.update(offset: 400))
        // Up by less than 24: stays folded; by more: unfolds.
        XCTAssertTrue(model.update(offset: 380))
        XCTAssertFalse(model.update(offset: 370))
        // Down again from the lowest point since.
        XCTAssertFalse(model.update(offset: 390))
        XCTAssertTrue(model.update(offset: 400))
    }

    func testTheTopZoneIsAlwaysWhole() {
        var model = NewsTabBarMinimize()
        _ = model.update(offset: 500)
        XCTAssertTrue(model.update(offset: 600))
        XCTAssertFalse(model.update(offset: 50))
    }

    func testDeepInTheFeedFollowsTravelWithoutTheTop() {
        var model = NewsTabBarMinimize()
        XCTAssertFalse(model.update(position: -500, isNearTop: false))
        XCTAssertTrue(model.update(position: -470, isNearTop: false))
        XCTAssertFalse(model.update(position: -500, isNearTop: false))
    }

    func testResetStartsFromTheNextOffset() {
        var model = NewsTabBarMinimize()
        _ = model.update(offset: 200)
        XCTAssertTrue(model.update(offset: 300))
        model.reset()
        XCTAssertFalse(model.update(offset: 310))
        XCTAssertTrue(model.update(offset: 340))
    }
}
