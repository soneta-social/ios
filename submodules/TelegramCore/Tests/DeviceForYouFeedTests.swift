import XCTest
import Postbox
@testable import TelegramCore

/// The device-built For you's picking, ordering and storage (`DeviceForYouFeedContext.swift`).
final class DeviceForYouFeedTests: XCTestCase {
    private let now: Int32 = 1_000_000_000
    private let day: Int32 = 24 * 60 * 60

    private func channel(_ id: Int64) -> PeerId {
        return PeerId(namespace: Namespaces.Peer.CloudChannel, id: PeerId.Id._internalFromInt64Value(id))
    }

    private func post(_ channel: Int64, _ id: Int32, age: Int32, engagement: Double, album: Int64? = nil) -> DeviceForYouPost {
        let message = FeedPageMessage(id: MessageId(peerId: self.channel(channel), namespace: Namespaces.Message.Cloud, id: id), timestamp: self.now - age, groupingKey: album)
        return DeviceForYouPost(message: message, engagement: engagement)
    }

    func testPicksTheChannelsStandoutPostsBestFirst() {
        let posts = [
            self.post(1, 1, age: 3600, engagement: 100),
            self.post(1, 2, age: 3600, engagement: 1000),
            self.post(1, 3, age: 3600, engagement: 100),
            self.post(1, 4, age: 3600, engagement: 500),
        ]
        let picks = deviceForYouChannelPicks(posts, now: self.now, shown: [], limit: 2)
        XCTAssertEqual(picks.map { $0.messages.map(\.id.id) }, [[2], [4]])
    }

    func testAnOlderPostLosesToAFresherOneOfEqualEngagement() {
        let posts = [
            self.post(1, 1, age: 4 * self.day, engagement: 100),
            self.post(1, 2, age: 3600, engagement: 100),
        ]
        let picks = deviceForYouChannelPicks(posts, now: self.now, shown: [], limit: 2)
        XCTAssertEqual(picks.map { $0.messages[0].id.id }, [2, 1])
        // Halved every two days: four days is a quarter.
        XCTAssertEqual(picks[1].score / picks[0].score, 0.25, accuracy: 0.01)
    }

    func testSkipsShownAndTooOldPosts() {
        let shownPost = self.post(1, 1, age: 3600, engagement: 1000)
        let posts = [
            shownPost,
            self.post(1, 2, age: 15 * self.day, engagement: 1000),
            self.post(1, 3, age: 3600, engagement: 10),
        ]
        let picks = deviceForYouChannelPicks(posts, now: self.now, shown: [shownPost.message.id], limit: 3)
        XCTAssertEqual(picks.map { $0.messages[0].id.id }, [3])
    }

    func testAnAlbumIsOnePick() {
        let posts = [
            self.post(1, 1, age: 3600, engagement: 50, album: 7),
            self.post(1, 2, age: 3600, engagement: 50, album: 7),
            self.post(1, 3, age: 3600, engagement: 10),
        ]
        let picks = deviceForYouChannelPicks(posts, now: self.now, shown: [], limit: 3)
        XCTAssertEqual(picks.map { $0.messages.map(\.id.id) }, [[1, 2], [3]])
        let items = deviceForYouItems(picks)
        XCTAssertEqual(items.count, 2)
        if case let .post(entry) = items[0] {
            XCTAssertEqual(entry.messageIds.map(\.id), [1, 2])
            XCTAssertEqual(entry.groupingKey, 7)
        } else {
            XCTFail("not a post")
        }
    }

    func testAnAlbumWithAShownMessageIsNotPickedAgain() {
        let first = self.post(1, 1, age: 3600, engagement: 50, album: 7)
        let posts = [first, self.post(1, 2, age: 3600, engagement: 50, album: 7)]
        XCTAssertTrue(deviceForYouChannelPicks(posts, now: self.now, shown: [first.message.id], limit: 3).isEmpty)
    }

    func testInterleaveKeepsAChannelsPostsApart() {
        let a1 = DeviceForYouPick(messages: [self.post(1, 1, age: 0, engagement: 0).message], score: 9)
        let a2 = DeviceForYouPick(messages: [self.post(1, 2, age: 0, engagement: 0).message], score: 8)
        let b1 = DeviceForYouPick(messages: [self.post(2, 1, age: 0, engagement: 0).message], score: 5)
        let a3 = DeviceForYouPick(messages: [self.post(1, 3, age: 0, engagement: 0).message], score: 4)
        XCTAssertEqual(deviceForYouInterleave([b1, a3, a2, a1]), [a1, b1, a2, a3])
    }

    func testCandidatesRankByListsNamingThemAndSkipExcluded() {
        let lists: [(weight: Double, channelIds: [PeerId])] = [
            (1, [self.channel(10), self.channel(11), self.channel(12)]),
            (1, [self.channel(12), self.channel(13)]),
            (2, [self.channel(13), self.channel(14), self.channel(14)]),
        ]
        let ranked = deviceForYouRankCandidates(lists: lists, excluded: [self.channel(11)])
        // 13: 1 + 2, 12: 2, 14: 2 (counted once per list), then 10; ties in the order first seen.
        XCTAssertEqual(ranked, [self.channel(13), self.channel(12), self.channel(14), self.channel(10)])
    }

    func testVotesMoveAChannelBetweenLists() {
        var preferences = DeviceFeedPreferences.empty.voting(channelId: self.channel(1), like: false)
        XCTAssertEqual(preferences.hiddenChannelIds, [self.channel(1).toInt64()])
        preferences = preferences.voting(channelId: self.channel(1), like: true)
        XCTAssertEqual(preferences, DeviceFeedPreferences(likedChannelIds: [self.channel(1).toInt64()], hiddenChannelIds: []))
    }

    func testPlanIsStaleWhenEmptyOrOld() {
        XCTAssertTrue(DeviceForYouPlan.empty.isStale(now: self.now))
        let plan = DeviceForYouPlan(candidateIds: [1], cursor: 0, candidatesTimestamp: self.now, expandedIds: [])
        XCTAssertFalse(plan.isStale(now: self.now + 60))
        XCTAssertTrue(plan.isStale(now: self.now + self.day))
    }

    func testDeviceCachesRoundTripAndHaveTheirOwnKeys() {
        let entry = EngineFeedEntry(position: EngineFeedPosition(date: 100, peerId: self.channel(5), id: 3), messageIds: [MessageId(peerId: self.channel(5), namespace: Namespaces.Message.Cloud, id: 3)], groupingKey: nil)
        let cached = CachedDeviceForYouFeed(items: [.post(entry)], plan: DeviceForYouPlan(candidateIds: [5, 6], cursor: 1, candidatesTimestamp: 7, expandedIds: [8]), shownMessageIds: entry.messageIds)
        XCTAssertEqual(CodableEntry(cached)?.get(CachedDeviceForYouFeed.self), cached)
        let preferences = DeviceFeedPreferences(likedChannelIds: [1], hiddenChannelIds: [2])
        XCTAssertEqual(CodableEntry(preferences)?.get(DeviceFeedPreferences.self), preferences)

        let ids = [forYouFeedCacheEntryId(), deviceForYouFeedCacheEntryId(), deviceFeedPreferencesEntryId(), feedInterestCategoriesEntryId(), addedFeedCacheEntryId(filterId: 0)]
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testTheDefaultMixRanksAsBeforeThePanel() {
        XCTAssertEqual(DeviceForYouRanking(mix: nil), DeviceForYouRanking(mix: EngineFeedMix(shares: [EngineFeedMix.fresh: 1.0 / 3.0, EngineFeedMix.popular: 1.0 / 3.0, EngineFeedMix.newChannels: 1.0 / 3.0])))
        let ranking = DeviceForYouRanking.default
        XCTAssertEqual(ranking.halfLife, 2.0 * 24.0 * 60.0 * 60.0, accuracy: 1.0)
        XCTAssertEqual(ranking.popularityExponent, 1.0, accuracy: 0.0001)
        XCTAssertEqual(ranking.generalListWeight, 1.0, accuracy: 0.0001)
        XCTAssertEqual(ranking.seedListWeight, 1.0, accuracy: 0.0001)
    }

    func testFreshAloneRanksByAgeNotEngagement() {
        let ranking = DeviceForYouRanking(mix: EngineFeedMix(shares: [EngineFeedMix.fresh: 1.0]))
        XCTAssertEqual(ranking.popularityExponent, 0.0)
        XCTAssertEqual(ranking.generalListWeight, 0.0)
        // A popular older post and a quiet new one: with Popular at 0 the new one wins.
        let posts = [self.post(1, 1, age: 2 * 24 * 60 * 60, engagement: 10000), self.post(1, 2, age: 60, engagement: 10)]
        let picks = deviceForYouChannelPicks(posts, now: self.now, shown: [], limit: 1, ranking: ranking)
        XCTAssertEqual(picks.first?.messages.first?.id, posts[1].message.id)
        let popular = deviceForYouChannelPicks(posts, now: self.now, shown: [], limit: 1, ranking: DeviceForYouRanking(mix: EngineFeedMix(shares: [EngineFeedMix.popular: 1.0])))
        XCTAssertEqual(popular.first?.messages.first?.id, posts[0].message.id)
    }

    func testStoredPreferencesWithoutAMixStillDecode() throws {
        let old = #"{"likedChannelIds":[1],"hiddenChannelIds":[2]}"#
        let decoded = try JSONDecoder().decode(DeviceFeedPreferences.self, from: Data(old.utf8))
        XCTAssertEqual(decoded, DeviceFeedPreferences(likedChannelIds: [1], hiddenChannelIds: [2]))
        let mix = EngineFeedMix(shares: [EngineFeedMix.fresh: 0.5, EngineFeedMix.popular: 0.5])
        let voted = DeviceFeedPreferences(likedChannelIds: [], hiddenChannelIds: [], mix: mix).voting(channelId: self.channel(1), like: true)
        XCTAssertEqual(voted.mix, mix)
    }

    /// The mix goes into the cache through Postbox's Codable encoder, which traps on a dictionary of numbers.
    func testAMixSurvivesPostboxStorage() throws {
        let mix = EngineFeedMix(shares: [EngineFeedMix.fresh: 0.69, EngineFeedMix.popular: 0.16, EngineFeedMix.newChannels: 0.15])
        let preferences = DeviceFeedPreferences(likedChannelIds: [1], hiddenChannelIds: [2], mix: mix)
        let entry = try XCTUnwrap(CodableEntry(preferences))
        XCTAssertEqual(entry.get(DeviceFeedPreferences.self), preferences)
        let withoutMix = DeviceFeedPreferences(likedChannelIds: [3], hiddenChannelIds: [])
        XCTAssertEqual(try XCTUnwrap(CodableEntry(withoutMix)).get(DeviceFeedPreferences.self), withoutMix)
    }
}
