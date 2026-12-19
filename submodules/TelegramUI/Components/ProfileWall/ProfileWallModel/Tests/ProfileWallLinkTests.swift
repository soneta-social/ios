import XCTest
@testable import ProfileWallModel

/// Soneta for Android's `ProfileWallLinkTest`, case for case: both apps read and write the same bios.
final class ProfileWallLinkTests: XCTestCase {
    func testAcceptsOneMarkedLine() {
        XCTAssertEqual(ProfileWallLink.parse("Wall: t.me/alex_wall"), "alex_wall")
        XCTAssertEqual(ProfileWallLink.parse("Bio\r\n  WALL: https://T.me/Alex_Wall/ \r\nMore"), "alex_wall")
    }

    func testAcceptsMarkedLinkAfterBioSentence() {
        let bio = "Android developer. Wall: t.me/example_wall"
        XCTAssertEqual(ProfileWallLink.parse(bio), "example_wall")
        XCTAssertNil(ProfileWallLink.append(bio, username: "another_wall", limit: 140))
        XCTAssertNil(ProfileWallLink.parse("My wall: t.me/example_wall"))
        XCTAssertNil(ProfileWallLink.parse("Android developer. t.me/example_wall"))
    }

    func testIgnoresUnmarkedAndAmbiguousLinks() {
        XCTAssertNil(ProfileWallLink.parse(nil))
        XCTAssertNil(ProfileWallLink.parse("t.me/alex_wall"))
        XCTAssertNil(ProfileWallLink.parse("My wall: t.me/alex_wall"))
        XCTAssertNil(ProfileWallLink.parse("Wall: t.me/first\nWall: t.me/second"))
    }

    func testRejectsInvitesMessageLinksAndOtherHosts() {
        XCTAssertNil(ProfileWallLink.parse("Wall: t.me/+private"))
        XCTAssertNil(ProfileWallLink.parse("Wall: t.me/alex_wall/123"))
        XCTAssertNil(ProfileWallLink.parse("Wall: https://t.me.example.org/alex_wall"))
        XCTAssertNil(ProfileWallLink.parse("Wall: t.me/12345"))
        XCTAssertNil(ProfileWallLink.parse("Wall: t.me/alex_wall?start=payload"))
    }

    func testAppendsExactlyOneLineWithoutTruncatingBio() {
        let result = "My bio\nWall: t.me/test_wall"
        let length = (result as NSString).length
        XCTAssertEqual(ProfileWallLink.append("My bio", username: "test_wall", limit: length), result)
        XCTAssertEqual(ProfileWallLink.append("My bio\n", username: "test_wall", limit: length), result)
        XCTAssertNil(ProfileWallLink.append("My bio", username: "test_wall", limit: length - 1))
        XCTAssertEqual(ProfileWallLink.append(nil, username: "test_wall", limit: 70), "Wall: t.me/test_wall")
        XCTAssertEqual(ProfileWallLink.parse(result), "test_wall")
        XCTAssertNil(ProfileWallLink.append(result, username: "second_wall", limit: 140))
        XCTAssertNil(ProfileWallLink.append(result + "\nWall: t.me/other", username: "third", limit: 140))
    }

    func testValidatesNewPublicAddress() {
        XCTAssertTrue(ProfileWallLink.validAddress("alex_123"))
        XCTAssertFalse(ProfileWallLink.validAddress("12345"))
        XCTAssertFalse(ProfileWallLink.validAddress("short_"))
        XCTAssertFalse(ProfileWallLink.validAddress("abcd"))
        XCTAssertFalse(ProfileWallLink.validAddress("t.me/example"))
        XCTAssertFalse(ProfileWallLink.validAddress("abcdefghijklmnopqrstuvwxyz1234567"))
    }

    func testRemoveTakesOnlyTheWallLinkOut() {
        XCTAssertNil(ProfileWallLink.remove("Just a bio"))
        XCTAssertNil(ProfileWallLink.remove(nil))
        XCTAssertEqual(ProfileWallLink.remove("Wall: t.me/my_wall"), "")
        XCTAssertEqual(ProfileWallLink.remove("Hello\nWall: t.me/my_wall"), "Hello")
        XCTAssertEqual(ProfileWallLink.remove("Hello\nWall: t.me/my_wall\nBye"), "Hello\nBye")
        XCTAssertEqual(ProfileWallLink.remove("Everyone can see your bio. Wall: t.me/parzl_wall"), "Everyone can see your bio.")
    }

    func testAppendThenRemoveRestoresTheBio() {
        let bio = "Designer from Lisbon"
        let withWall = ProfileWallLink.append(bio, username: "my_wall", limit: 140)
        XCTAssertEqual(ProfileWallLink.parse(withWall), "my_wall")
        XCTAssertEqual(ProfileWallLink.remove(withWall), bio)
    }

    func testSuggestedAddress() {
        XCTAssertEqual(ProfileWallLink.suggestedAddress(publicUsername: "alex", randomSixDigits: { 123456 }), "alex_wall")
        XCTAssertEqual(ProfileWallLink.suggestedAddress(publicUsername: nil, randomSixDigits: { 123456 }), "wall123456")
        let long = String(repeating: "a", count: 32)
        let suggested = ProfileWallLink.suggestedAddress(publicUsername: long)
        XCTAssertEqual(suggested.count, 32)
        XCTAssertTrue(ProfileWallLink.validAddress(suggested))
    }
}
