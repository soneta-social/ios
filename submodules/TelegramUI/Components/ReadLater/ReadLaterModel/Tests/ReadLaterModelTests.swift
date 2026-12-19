import XCTest
@testable import ReadLaterModel

final class ReadLaterModelTests: XCTestCase {
    private func entry(id: Int32, savedAt: Double, text: String = "Hello world", isRead: Bool = false, position: Int = 0, ranges: [ReadLaterRange] = []) -> ReadLaterEntry {
        return ReadLaterEntry(peerId: -100, messageNamespace: 0, messageId: id, savedAt: savedAt, title: "Channel", text: text, isRead: isRead, position: position, ranges: ranges)
    }

    func testInvalidRangesAreDroppedAndPositionClamped() {
        let value = self.entry(id: 1, savedAt: 1, text: "abc", position: 10, ranges: [
            ReadLaterRange(style: .bold, start: 0, length: 3),
            ReadLaterRange(style: .italic, start: -1, length: 1),
            ReadLaterRange(style: .code, start: 2, length: 2),
            ReadLaterRange(style: .strike, start: 1, length: 0)
        ])
        XCTAssertEqual(value.position, 3)
        XCTAssertEqual(value.ranges, [ReadLaterRange(style: .bold, start: 0, length: 3)])
        XCTAssertEqual(self.entry(id: 1, savedAt: 1, position: -4).position, 0)
    }

    func testSpoilersAreMaskedKeepingWhitespaceAndLength() {
        let value = self.entry(id: 1, savedAt: 1, text: "see a b here", ranges: [ReadLaterRange(style: .spoiler, start: 4, length: 3)])
        XCTAssertEqual(value.maskedText, "see ● ● here")
        XCTAssertTrue(value.hasSpoilers)
        // An emoji is two UTF-16 units: both are masked, so the text keeps its length in UTF-16.
        let emoji = self.entry(id: 2, savedAt: 1, text: "x😀y", ranges: [ReadLaterRange(style: .spoiler, start: 1, length: 2)])
        XCTAssertEqual((emoji.maskedText as NSString).length, ("x😀y" as NSString).length)
        XCTAssertEqual(emoji.maskedText, "x●●y")
        XCTAssertEqual(self.entry(id: 3, savedAt: 1).maskedText, "Hello world")
    }

    func testSectionsAreUnreadThenReadNewestFirst() {
        var state = ReadLaterState()
        state.store(self.entry(id: 1, savedAt: 10))
        state.store(self.entry(id: 2, savedAt: 30, isRead: true))
        state.store(self.entry(id: 3, savedAt: 20))
        state.store(self.entry(id: 4, savedAt: 5, isRead: true))
        let sections = state.sections
        XCTAssertEqual(sections.unread.map(\.messageId), [3, 1])
        XCTAssertEqual(sections.read.map(\.messageId), [2, 4])
    }

    func testStoreReplacesTheSameMessageAndRemoveDropsIt() {
        var state = ReadLaterState()
        state.store(self.entry(id: 1, savedAt: 10, text: "old"))
        state.store(self.entry(id: 1, savedAt: 11, text: "new"))
        XCTAssertEqual(state.entries.count, 1)
        XCTAssertEqual(state.entries[0].text, "new")
        state.setRead(state.entries[0].key, true)
        XCTAssertTrue(state.entries[0].isRead)
        state.remove(state.entries[0].key)
        XCTAssertTrue(state.entries.isEmpty)
    }

    func testPositionIsKeptOnlyForTheEntryTheReaderOpened() {
        var state = ReadLaterState()
        let saved = self.entry(id: 1, savedAt: 10)
        state.store(saved)
        state.setPosition(saved.key, savedAt: 9, position: 4)
        XCTAssertEqual(state.entries[0].position, 0)
        state.setPosition(saved.key, savedAt: 10, position: 4)
        XCTAssertEqual(state.entries[0].position, 4)
        state.setPosition(saved.key, savedAt: 10, position: 400)
        XCTAssertEqual(state.entries[0].position, saved.text.utf16.count)
    }

    func testRoundTripAndUnknownStylesAreSkipped() throws {
        var state = ReadLaterState(fontSize: 22)
        state.store(self.entry(id: 7, savedAt: 3, isRead: true, position: 2, ranges: [ReadLaterRange(style: .quote, start: 0, length: 5)]))
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(ReadLaterState.self, from: data), state)

        let future = """
        {"fontSize": 99, "entries": [{"peerId": 1, "messageNamespace": 0, "messageId": 2, "savedAt": 1, "title": "t", "text": "abcdef", "isRead": false,
        "ranges": [{"style": "sparkle", "start": 0, "length": 1}, {"style": "bold", "start": 1, "length": 2}]}]}
        """
        let decoded = try JSONDecoder().decode(ReadLaterState.self, from: Data(future.utf8))
        XCTAssertEqual(decoded.fontSize, ReadLaterState.fontSizes.upperBound)
        XCTAssertEqual(decoded.entries[0].ranges, [ReadLaterRange(style: .bold, start: 1, length: 2)])
        XCTAssertEqual(decoded.entries[0].position, 0)
    }
}
