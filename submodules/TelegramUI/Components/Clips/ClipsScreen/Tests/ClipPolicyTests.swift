import XCTest

final class ClipPolicyTests: XCTestCase {
    func testRefreshFindsClipsBeyondEmptyBatch() {
        var refresh = ClipRefresh<Int>()
        refresh.begin([1, 2])
        XCTAssertFalse(refresh.order([1, 2], finished: false).reset)
        let next = refresh.order([1, 2, 3], finished: true)
        XCTAssertTrue(next.reset)
        XCTAssertEqual(next.ids, [3, 1, 2])
        let updated = refresh.order([1, 2, 3, 4], finished: true)
        XCTAssertFalse(updated.reset)
        XCTAssertEqual(updated.ids, [3, 1, 2, 4])
    }

    func testRefreshDoesNotRewindOnRepeatedResults() {
        var refresh = ClipRefresh<Int>()
        refresh.begin([1, 2])
        XCTAssertTrue(refresh.order([3, 1, 2], finished: true).reset)
        refresh.begin([3, 1, 2])
        XCTAssertFalse(refresh.order([3, 1, 2], finished: true).reset)
        XCTAssertFalse(refresh.order([3, 1, 2, 4], finished: true).reset)
    }

    func testShortPortraitOrSquare() {
        XCTAssertTrue(ClipPolicy.accepts(duration: 180, width: 720, height: 1280))
        XCTAssertTrue(ClipPolicy.accepts(duration: 0.5, width: 720, height: 720))
        XCTAssertFalse(ClipPolicy.accepts(duration: 181, width: 720, height: 1280))
        XCTAssertFalse(ClipPolicy.accepts(duration: 15, width: 1280, height: 720))
        XCTAssertFalse(ClipPolicy.accepts(duration: 0, width: 720, height: 1280))
        XCTAssertFalse(ClipPolicy.accepts(duration: 30, width: 0, height: 0))
    }

    func testPagingAndOverscroll() {
        XCTAssertEqual(ClipPolicy.page(offset: -90, height: 800, count: 3), 0)
        XCTAssertEqual(ClipPolicy.page(offset: 399, height: 800, count: 3), 0)
        XCTAssertEqual(ClipPolicy.page(offset: 415, height: 800, count: 3), 1)
        XCTAssertEqual(ClipPolicy.page(offset: 2100, height: 800, count: 3), 2)
        XCTAssertEqual(ClipPolicy.page(offset: 800, height: 800, count: 0), 0)
        XCTAssertEqual(ClipPolicy.page(offset: 100, height: 0, count: 3), 0)
    }
}
