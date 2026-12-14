import XCTest
import ProxyFallbackCore

final class ProxyFallbackListTests: XCTestCase {
    private let plain = "0123456789abcdef0123456789abcdef"
    private let fakeTls = "ee0123456789abcdef0123456789abcdef7777772e676f6f676c652e636f6d"

    func testParsesLinksInOrderAndSkipsCommentsAndDuplicates() {
        let text = "# Soneta proxy list\n"
            + "\n"
            + "tg://proxy?server=1.2.3.4&port=443&secret=\(self.fakeTls)\n"
            + "https://t.me/proxy?server=Proxy.Example.com&port=8443&secret=dd\(self.plain)\r\n"
            + "tg://proxy?server=1.2.3.4&port=443&secret=\(self.fakeTls.uppercased())\n"
        let entries = ProxyFallbackList.parse(text)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].host, "1.2.3.4")
        XCTAssertEqual(entries[0].port, 443)
        XCTAssertEqual(entries[0].secret, self.fakeTls)
        XCTAssertEqual(entries[1].host, "proxy.example.com")
        XCTAssertEqual(entries[1].secret, "dd" + self.plain)
    }

    func testDropsInvalidEntries() {
        XCTAssertNil(ProxyFallbackList.parseLink("tg://socks?server=1.2.3.4&port=1080"))
        XCTAssertNil(ProxyFallbackList.parseLink("tg://proxy?server=1.2.3.4&port=0&secret=\(self.plain)"))
        XCTAssertNil(ProxyFallbackList.parseLink("tg://proxy?server=1.2.3.4&port=70000&secret=\(self.plain)"))
        XCTAssertNil(ProxyFallbackList.parseLink("tg://proxy?server=1.2.3.4&port=443&secret=abc"))
        XCTAssertNil(ProxyFallbackList.parseLink("tg://proxy?server=1.2.3.4&port=443"))
        XCTAssertNil(ProxyFallbackList.parseLink("tg://proxy?server=300.2.3.4&port=443&secret=\(self.plain)"))
        XCTAssertNil(ProxyFallbackList.parseLink("tg://proxy?server=bad_host&port=443&secret=\(self.plain)"))
        XCTAssertNil(ProxyFallbackList.parseLink("tg://proxy?server=2001:db8::1&port=443&secret=\(self.plain)"))
        XCTAssertNil(ProxyFallbackList.parseLink("tg://proxy?server=1.2.3.4&port=443&secret=ee\(self.plain)"))
        XCTAssertNil(ProxyFallbackList.parseLink("tg://proxy?server=%zz&port=443&secret=\(self.plain)"))
        // A fake TLS domain that is not text: MtProtoKit would refuse the secret.
        XCTAssertNil(ProxyFallbackList.parseLink("tg://proxy?server=1.2.3.4&port=443&secret=ee\(self.plain)ff"))
    }

    func testValidatesHosts() {
        XCTAssertTrue(ProxyFallbackList.isValidHost("10.0.0.1"))
        XCTAssertTrue(ProxyFallbackList.isValidHost("a-b.example.org"))
        XCTAssertFalse(ProxyFallbackList.isValidHost("1.2.3"))
        XCTAssertFalse(ProxyFallbackList.isValidHost("01.2.3.4"))
        XCTAssertFalse(ProxyFallbackList.isValidHost("-a.example.org"))
        XCTAssertFalse(ProxyFallbackList.isValidHost("a..example.org"))
        XCTAssertFalse(ProxyFallbackList.isValidHost(""))
    }

    func testCapsTheListLength() {
        var text = ""
        for i in 0 ..< ProxyFallbackList.maxEntries + 10 {
            text += "tg://proxy?server=10.0.\(i / 250).\(i % 250)&port=443&secret=\(self.plain)\n"
        }
        XCTAssertEqual(ProxyFallbackList.parse(text).count, ProxyFallbackList.maxEntries)
    }

    func testCandidatesPutTheLastGoodProxyFirstAndSkipFailedOnes() {
        let a = ProxyFallbackList.Entry(host: "1.1.1.1", port: 443, secret: self.plain)
        let b = ProxyFallbackList.Entry(host: "2.2.2.2", port: 443, secret: self.plain)
        let c = ProxyFallbackList.Entry(host: "3.3.3.3", port: 443, secret: self.plain)
        let list = [a, b, c]

        XCTAssertEqual(ProxyFallbackList.candidates(list, lastGood: c, skip: []), [c, a, b])
        XCTAssertEqual(ProxyFallbackList.candidates(list, lastGood: nil, skip: [b]), [a, c])
        XCTAssertEqual(ProxyFallbackList.candidates(list, lastGood: c, skip: [c]), [a, b])

        let unlisted = ProxyFallbackList.Entry(host: "4.4.4.4", port: 443, secret: self.plain)
        XCTAssertEqual(ProxyFallbackList.candidates(list, lastGood: unlisted, skip: []), [unlisted, a, b, c])
    }

    func testPicksTheFastestAnsweringProxy() {
        let a = ProxyFallbackList.Entry(host: "1.1.1.1", port: 443, secret: self.plain)
        let b = ProxyFallbackList.Entry(host: "2.2.2.2", port: 443, secret: self.plain)
        let c = ProxyFallbackList.Entry(host: "3.3.3.3", port: 443, secret: self.plain)
        let d = ProxyFallbackList.Entry(host: "4.4.4.4", port: 443, secret: self.plain)

        let result = ProxyFallbackList.pickFastest([a, b, c, d], pings: [a: -1.0, b: 0.4, c: 0.2])
        XCTAssertEqual(result.best, c)
        XCTAssertEqual(result.failed, [a, d])

        let tie = ProxyFallbackList.pickFastest([a, b], pings: [a: 0.3, b: 0.3])
        XCTAssertEqual(tie.best, a)

        let none = ProxyFallbackList.pickFastest([a, b], pings: [:])
        XCTAssertNil(none.best)
        XCTAssertEqual(none.failed, [a, b])
    }

    func testSecretBytesAreMtProtoKitsSerializedSecret() {
        let entry = ProxyFallbackList.Entry(host: "1.2.3.4", port: 443, secret: "dd" + self.plain)
        XCTAssertEqual(entry.secretData.count, 17)
        XCTAssertEqual(entry.secretData.first, 0xdd)
        let fakeTls = ProxyFallbackList.Entry(host: "1.2.3.4", port: 443, secret: self.fakeTls)
        XCTAssertEqual(String(data: fakeTls.secretData.subdata(in: 17 ..< fakeTls.secretData.count), encoding: .utf8), "www.google.com")
        XCTAssertEqual(entry.link, "tg://proxy?server=1.2.3.4&port=443&secret=dd\(self.plain)")
    }

    /// The copy bundled with the app must parse: a first launch where Telegram is blocked has nothing else.
    func testTheBundledListParses() throws {
        // The test's `data` (`:ProxyFallbackResources`), in its runfiles.
        let environment = ProcessInfo.processInfo.environment
        guard let runfiles = environment["TEST_SRCDIR"], let workspace = environment["TEST_WORKSPACE"] else {
            throw XCTSkip("not run by bazel test")
        }
        let path = "\(runfiles)/\(workspace)/submodules/ProxyFallback/Resources/soneta_proxies.txt"
        let text = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertGreaterThan(ProxyFallbackList.parse(text).count, 10)
    }
}

final class ProxyFallbackStringsTests: XCTestCase {
    func testRussianPacksReadRussian() {
        XCTAssertEqual(ProxyFallbackStrings(languageCode: "ru").automaticLabel, "авто")
        XCTAssertEqual(ProxyFallbackStrings(languageCode: "en").automaticLabel, "auto")
        XCTAssertEqual(ProxyFallbackStrings(languageCode: "uk").automaticLabel, "auto")
    }
}
