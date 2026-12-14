import XCTest
import NewsFeedSupport

final class NewsFeedMixTests: XCTestCase {
    private func assertShares(_ shares: [Double], _ expected: [Double], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(shares.count, expected.count, file: file, line: line)
        for (a, b) in zip(shares, expected) {
            XCTAssertEqual(a, b, accuracy: 0.0001, file: file, line: line)
        }
        XCTAssertEqual(shares.reduce(0, +), 1.0, accuracy: 0.0001, file: file, line: line)
    }

    func testOthersKeepTheirProportions() {
        let start = [0.5, 0.3, 0.2]
        self.assertShares(newsMixShares(start: start, index: 0, value: 0.0), [0.0, 0.6, 0.4])
        self.assertShares(newsMixShares(start: start, index: 0, value: 1.0), [1.0, 0.0, 0.0])
        // Back from 100 % with the same touch-down shares: the old mix again.
        self.assertShares(newsMixShares(start: start, index: 0, value: 0.5), start)
    }

    func testOthersAtZeroSplitTheRestEvenly() {
        self.assertShares(newsMixShares(start: [1.0, 0.0, 0.0], index: 0, value: 0.4), [0.4, 0.3, 0.3])
    }

    func testValuesAreClamped() {
        self.assertShares(newsMixShares(start: [0.5, 0.5], index: 1, value: 1.7), [0.0, 1.0])
        XCTAssertEqual(newsMixShares(start: [1.0], index: 0, value: 0.2), [1.0])
    }

    func testPercentsAddUpToAHundred() {
        XCTAssertEqual(newsMixPercents(newsMixEvenShares(count: 3)), [34, 33, 33])
        XCTAssertEqual(newsMixPercents([0.125, 0.125, 0.75]), [13, 12, 75])
        XCTAssertEqual(newsMixPercents([0.0, 0.0]), [0, 0])
    }

    func testTopicsOnFromFivePercent() {
        XCTAssertEqual(newsMixSelectedTopics(ids: [1, 2, 3], shares: [0.9, 0.05, 0.049]), [1, 2])
    }
}
