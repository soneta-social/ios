import Foundation
import Postbox
import SwiftSignalKit
import MtProtoKit
internal import TelegramApi

// The For you feed built on the device (`EngineFeedSource.device`), for accounts the server's feed is not offered to.
// Its channels are the server's channel recommendations (`channels.getChannelRecommendations`): the general list and
// each seed's, a seed being a channel the user liked a post of or one of their most recently active subscribed
// channels. A channel named by more lists ranks higher. A batch visits the next few channels in that order, reads each
// one's latest posts (`messages.getHistory`, stored as the server feed's posts are) and picks its best: engagement
// (views, reactions, forwards) over the channel's median, halved for every two days of age. Picks are interleaved so
// that two posts of one channel never follow each other while another channel's are left. At the end of the list the
// visited channels' own recommendations extend it once per batch.

/// The most recently active subscribed channels whose recommendations seed the list (liked channels come first).
private let deviceForYouSeedLimit = 12
/// Channels read at once for a batch.
private let deviceForYouChannelsPerStep = 8
/// A batch reads more channels until it has this many picks, or has read `deviceForYouMaxChannelsPerBatch`.
private let deviceForYouMinimumBatchPicks = 6
private let deviceForYouMaxChannelsPerBatch = 24
/// How many of a channel's latest posts are read, and how many of them may be picked for one batch.
private let deviceForYouHistoryLimit: Int32 = 15
private let deviceForYouPicksPerChannel = 2
/// Posts older than this are never picked.
private let deviceForYouMaxPostAge: Int32 = 14 * 24 * 60 * 60
/// The age at which a post's score halves.
private let deviceForYouHalfLife: Double = 2.0 * 24.0 * 60.0 * 60.0
/// The channel list is built again when it is older than this.
private let deviceForYouCandidateLifetime: Int32 = 6 * 60 * 60
/// Visited channels whose own recommendations extend the list when it runs out, per batch.
private let deviceForYouExpansionSeeds = 6
private let deviceForYouSnapshotLimit = 300
/// Posts remembered as shown, so that a refresh never brings one back.
private let deviceForYouShownLimit = 3000
/// Votes remembered.
private let deviceFeedPreferencesLimit = 200

/// The device-built For you's votes (`feed.likePost` / `feed.dislikePost` stay on the device): a liked post's channel
/// seeds the recommendations, a disliked post's channel is never visited again.
struct DeviceFeedPreferences: Codable, Equatable {
    var likedChannelIds: [Int64]
    var hiddenChannelIds: [Int64]
    /// The tuning panel's mix (`EngineFeedMix`); nil until the user applies one. Missing in entries stored before it.
    var mix: EngineFeedMix?

    init(likedChannelIds: [Int64], hiddenChannelIds: [Int64], mix: EngineFeedMix? = nil) {
        self.likedChannelIds = likedChannelIds
        self.hiddenChannelIds = hiddenChannelIds
        self.mix = mix
    }

    static let empty = DeviceFeedPreferences(likedChannelIds: [], hiddenChannelIds: [])

    /// The preferences after a vote on a post of `channelId`: the newest vote last, each list capped.
    func voting(channelId: PeerId, like: Bool) -> DeviceFeedPreferences {
        let id = channelId.toInt64()
        var liked = self.likedChannelIds.filter { $0 != id }
        var hidden = self.hiddenChannelIds.filter { $0 != id }
        if like {
            liked.append(id)
        } else {
            hidden.append(id)
        }
        return DeviceFeedPreferences(likedChannelIds: Array(liked.suffix(deviceFeedPreferencesLimit)), hiddenChannelIds: Array(hidden.suffix(deviceFeedPreferencesLimit)), mix: self.mix)
    }
}

/// What the tuning panel's mix (`EngineFeedMix`: fresh, popular, new channels, a third each by default) changes in
/// the device-built For you. At the default mix every value is the one the feed had before the panel.
struct DeviceForYouRanking: Equatable {
    /// The age at which a post's score halves: 2 days at the default, shorter as Fresh grows (8 h at 100 %), longer as
    /// it shrinks (13 days at 5 % and below).
    var halfLife: Double
    /// Engagement over the channel's median is raised to this: 1 at the default, 0 (age alone) without Popular, 3 at
    /// 100 %.
    var popularityExponent: Double
    /// The weight of the general recommendations list against the seeds' lists (similar to the user's channels): 1
    /// and 1 at the default; New channels at 100 % keeps only the general list, at 0 only the seeds'.
    var generalListWeight: Double
    var seedListWeight: Double

    static let `default` = DeviceForYouRanking(mix: nil)

    init(mix: EngineFeedMix?) {
        let third = 1.0 / 3.0
        let fresh = mix?.share(EngineFeedMix.fresh) ?? third
        let popular = mix?.share(EngineFeedMix.popular) ?? third
        let discovery = mix?.share(EngineFeedMix.newChannels) ?? third
        self.halfLife = deviceForYouHalfLife * third / max(fresh, 0.05)
        self.popularityExponent = 3.0 * popular
        self.generalListWeight = 3.0 * discovery
        self.seedListWeight = 1.5 * (1.0 - discovery)
    }
}

/// Where the device-built For you is in its channels, stored with its list.
struct DeviceForYouPlan: Codable, Equatable {
    /// Recommended channels, best first.
    var candidateIds: [Int64]
    /// The next channel a batch reads.
    var cursor: Int32
    /// When `candidateIds` was built (0: never).
    var candidatesTimestamp: Int32
    /// Channels whose own recommendations were asked for already.
    var expandedIds: [Int64]

    static let empty = DeviceForYouPlan(candidateIds: [], cursor: 0, candidatesTimestamp: 0, expandedIds: [])

    func isStale(now: Int32) -> Bool {
        return self.candidateIds.isEmpty || self.candidatesTimestamp + deviceForYouCandidateLifetime < now
    }
}

struct CachedDeviceForYouFeed: Codable, Equatable {
    var items: [EngineForYouItem]
    var plan: DeviceForYouPlan
    /// Oldest first.
    var shownMessageIds: [MessageId]
}

/// One post a channel's history gave, with its engagement (`deviceForYouEngagement`).
struct DeviceForYouPost: Equatable {
    let message: FeedPageMessage
    let engagement: Double
}

/// A post (or album) picked for the feed.
struct DeviceForYouPick: Equatable {
    /// Ascending ids.
    let messages: [FeedPageMessage]
    let score: Double

    var peerId: PeerId {
        return self.messages[0].id.peerId
    }
}

func deviceForYouEngagement(views: Int?, reactions: Int, forwards: Int?) -> Double {
    return Double(views ?? 0) + 20.0 * Double(reactions) + 30.0 * Double(forwards ?? 0)
}

/// A channel's best posts not shown yet, at most `limit`, best first. An album is one pick, scored by its best
/// message. A post older than `deviceForYouMaxPostAge` is never picked. The score is the post's engagement over the
/// median of the channel's posts given (so a small channel's hit competes with a large one's), halved every
/// `deviceForYouHalfLife` of age.
func deviceForYouChannelPicks(_ posts: [DeviceForYouPost], now: Int32, shown: Set<MessageId>, limit: Int, ranking: DeviceForYouRanking = .default) -> [DeviceForYouPick] {
    var groups: [[DeviceForYouPost]] = []
    var albumIndex: [Int64: Int] = [:]
    for post in posts {
        if let key = post.message.groupingKey {
            if let index = albumIndex[key] {
                groups[index].append(post)
                continue
            }
            albumIndex[key] = groups.count
        }
        groups.append([post])
    }
    if groups.isEmpty {
        return []
    }
    let engagements = groups.map { group in group.map(\.engagement).max() ?? 0.0 }
    let sortedEngagements = engagements.sorted()
    let median = max(sortedEngagements[sortedEngagements.count / 2], 1.0)

    var picks: [(pick: DeviceForYouPick, order: Int)] = []
    for (index, group) in groups.enumerated() {
        if group.contains(where: { shown.contains($0.message.id) }) {
            continue
        }
        let newest = group.map(\.message.timestamp).max() ?? 0
        let age = max(0, now - newest)
        if age > deviceForYouMaxPostAge {
            continue
        }
        let decay = pow(0.5, Double(age) / ranking.halfLife)
        let messages = group.map(\.message).sorted(by: { $0.id < $1.id })
        picks.append((DeviceForYouPick(messages: messages, score: pow(engagements[index] / median, ranking.popularityExponent) * decay), index))
    }
    picks.sort(by: { lhs, rhs in
        if lhs.pick.score != rhs.pick.score {
            return lhs.pick.score > rhs.pick.score
        }
        return lhs.order < rhs.order
    })
    return Array(picks.prefix(limit).map(\.pick))
}

/// Picks best first, except that a pick never follows one of its own channel while another channel's is left.
func deviceForYouInterleave(_ picks: [DeviceForYouPick]) -> [DeviceForYouPick] {
    var remaining = picks.enumerated().sorted(by: { lhs, rhs in
        if lhs.element.score != rhs.element.score {
            return lhs.element.score > rhs.element.score
        }
        return lhs.offset < rhs.offset
    }).map(\.element)
    var result: [DeviceForYouPick] = []
    while !remaining.isEmpty {
        let last = result.last?.peerId
        let index = remaining.firstIndex(where: { $0.peerId != last }) ?? 0
        result.append(remaining.remove(at: index))
    }
    return result
}

/// Recommended channels best first: by the summed weight of the lists that name them, ties in the order first seen
/// (the server's lists are ordered); never an excluded channel.
func deviceForYouRankCandidates(lists: [(weight: Double, channelIds: [PeerId])], excluded: Set<PeerId>) -> [PeerId] {
    var scores: [PeerId: Double] = [:]
    var order: [PeerId] = []
    for list in lists {
        var seenInList = Set<PeerId>()
        for id in list.channelIds where !excluded.contains(id) && !seenInList.contains(id) {
            seenInList.insert(id)
            if scores[id] == nil {
                order.append(id)
            }
            scores[id, default: 0] += list.weight
        }
    }
    return order.enumerated().sorted(by: { lhs, rhs in
        let lhsScore = scores[lhs.element] ?? 0
        let rhsScore = scores[rhs.element] ?? 0
        if lhsScore != rhsScore {
            return lhsScore > rhsScore
        }
        return lhs.offset < rhs.offset
    }).map(\.element)
}

/// The For you items a batch's picks make, in order.
func deviceForYouItems(_ picks: [DeviceForYouPick]) -> [EngineForYouItem] {
    return forYouItems(from: picks.map { pick -> ForYouBatchElement in
        return pick.messages.count == 1 ? .message(pick.messages[0]) : .group(pick.messages)
    })
}

private func deviceFeedNow() -> Int32 {
    return Int32(Date().timeIntervalSince1970)
}

private func apiMessagesContents(_ result: Api.messages.Messages) -> (messages: [Api.Message], chats: [Api.Chat], users: [Api.User])? {
    switch result {
    case let .messages(data):
        return (data.messages, data.chats, data.users)
    case let .messagesSlice(data):
        return (data.messages, data.chats, data.users)
    case let .channelMessages(data):
        return (data.messages, data.chats, data.users)
    case .messagesNotModified:
        return nil
    }
}

/// The subscribed broadcast channels, most recently active first, from the main and archived chat lists.
private func deviceFeedSubscribedChannels(postbox: Postbox, accountPeerId: PeerId) -> Signal<[PeerId], NoError> {
    let summaryComponents = ChatListEntrySummaryComponents()
    let groupIds: [PeerGroupId] = [.root, Namespaces.PeerGroup.archive]
    return combineLatest(groupIds.map { groupId -> Signal<[(ChatListIndex, PeerId)], NoError> in
        return postbox.tailChatListView(groupId: groupId, filterPredicate: nil, count: 500, summaryComponents: summaryComponents, extractCachedData: nil, accountPeerId: accountPeerId)
        |> take(1)
        |> map { view, _ -> [(ChatListIndex, PeerId)] in
            var result: [(ChatListIndex, PeerId)] = []
            for entry in view.entries {
                if case let .MessageEntry(data) = entry, let channel = data.renderedPeer.peer as? TelegramChannel, case .broadcast = channel.info {
                    result.append((data.index, channel.id))
                }
            }
            return result
        }
    })
    |> map { lists -> [PeerId] in
        return lists.flatMap { $0 }.sorted(by: { $0.0 > $1.0 }).map(\.1)
    }
}

/// `channels.getChannelRecommendations` for `seed` (nil: the general list): the broadcast channels, in the server's
/// order, their peers stored. nil on a network error; empty for a seed that cannot be addressed.
private func requestDeviceFeedRecommendations(account: Account, seed: PeerId?) -> Signal<[PeerId]?, NoError> {
    return account.postbox.transaction { transaction -> (Bool, Api.InputChannel?) in
        guard let seed else {
            return (true, nil)
        }
        guard let inputChannel = transaction.getPeer(seed).flatMap(apiInputChannel) else {
            return (false, nil)
        }
        return (true, inputChannel)
    }
    |> mapToSignal { canAsk, inputChannel -> Signal<[PeerId]?, NoError> in
        guard canAsk else {
            return .single([])
        }
        return account.network.request(Api.functions.channels.getChannelRecommendations(flags: inputChannel == nil ? 0 : 1 << 0, channel: inputChannel))
        |> map(Optional.init)
        |> `catch` { error -> Signal<Api.messages.Chats?, NoError> in
            Logger.shared.log("DeviceForYouFeed", "getChannelRecommendations(\(seed.flatMap { "\($0)" } ?? "general")): \(error.errorDescription ?? "error")")
            return .single(nil)
        }
        |> mapToSignal { result -> Signal<[PeerId]?, NoError> in
            guard let result else {
                return .single(nil)
            }
            let chats: [Api.Chat]
            switch result {
            case let .chats(data):
                chats = data.chats
            case let .chatsSlice(data):
                chats = data.chats
            }
            return account.postbox.transaction { transaction -> [PeerId]? in
                updatePeers(transaction: transaction, accountPeerId: account.peerId, peers: AccumulatedPeers(transaction: transaction, chats: chats, users: []))
                return chats.compactMap { chat -> PeerId? in
                    guard let channel = transaction.getPeer(chat.peerId) as? TelegramChannel, case .broadcast = channel.info else {
                        return nil
                    }
                    return channel.id
                }
            }
        }
    }
}

/// A channel's latest posts (`messages.getHistory`), stored as the server feed's are, with their engagement. Service
/// messages and empty ones are left out; a network error gives none.
private func fetchDeviceFeedChannelPosts(account: Account, peerId: PeerId) -> Signal<[DeviceForYouPost], NoError> {
    return account.postbox.transaction { transaction -> Api.InputPeer? in
        return transaction.getPeer(peerId).flatMap(apiInputPeer)
    }
    |> mapToSignal { inputPeer -> Signal<[DeviceForYouPost], NoError> in
        guard let inputPeer else {
            return .single([])
        }
        return account.network.request(Api.functions.messages.getHistory(peer: inputPeer, offsetId: 0, offsetDate: 0, addOffset: 0, limit: deviceForYouHistoryLimit, maxId: 0, minId: 0, hash: 0))
        |> map(Optional.init)
        |> `catch` { error -> Signal<Api.messages.Messages?, NoError> in
            Logger.shared.log("DeviceForYouFeed", "getHistory(\(peerId)): \(error.errorDescription ?? "error")")
            return .single(nil)
        }
        |> mapToSignal { result -> Signal<[DeviceForYouPost], NoError> in
            guard let result, let contents = apiMessagesContents(result) else {
                return .single([])
            }
            let apiMessages = contents.messages.filter { message in
                if case .message = message {
                    return true
                }
                return false
            }
            return account.postbox.transaction { transaction -> [DeviceForYouPost] in
                let stored = storeFeedMessages(transaction: transaction, accountPeerId: account.peerId, messages: apiMessages, chats: contents.chats, users: contents.users)
                return stored.compactMap { page -> DeviceForYouPost? in
                    guard let message = transaction.getMessage(page.id) else {
                        return nil
                    }
                    if message.media.contains(where: { $0 is TelegramMediaAction }) || (message.text.isEmpty && message.media.isEmpty) {
                        return nil
                    }
                    var views: Int?
                    var forwards: Int?
                    var reactions = 0
                    for attribute in message.attributes {
                        if let attribute = attribute as? ViewCountMessageAttribute {
                            views = attribute.count
                        } else if let attribute = attribute as? ForwardCountMessageAttribute {
                            forwards = attribute.count
                        } else if let attribute = attribute as? ReactionsMessageAttribute {
                            reactions = attribute.reactions.reduce(0, { $0 + Int($1.count) })
                        }
                    }
                    return DeviceForYouPost(message: page, engagement: deviceForYouEngagement(views: views, reactions: reactions, forwards: forwards))
                }
            }
        }
    }
}

private func deviceFeedPreferences(postbox: Postbox) -> Signal<DeviceFeedPreferences, NoError> {
    return postbox.transaction { transaction -> DeviceFeedPreferences in
        return transaction.retrieveItemCacheEntry(id: deviceFeedPreferencesEntryId())?.get(DeviceFeedPreferences.self) ?? .empty
    }
}

/// The tuning panel's mix, kept with the device feed's votes (the server's feed takes only its topics on or off).
func _internal_feedMix(account: Account) -> Signal<EngineFeedMix?, NoError> {
    return deviceFeedPreferences(postbox: account.postbox)
    |> map { $0.mix }
}

/// Stores the mix. The device-built For you's channel list is built again at its next batch: New channels changes it.
func _internal_setFeedMix(account: Account, mix: EngineFeedMix) -> Signal<Never, NoError> {
    return account.postbox.transaction { transaction -> Void in
        var current = transaction.retrieveItemCacheEntry(id: deviceFeedPreferencesEntryId())?.get(DeviceFeedPreferences.self) ?? .empty
        current.mix = mix
        if let entry = CodableEntry(current) {
            transaction.putItemCacheEntry(id: deviceFeedPreferencesEntryId(), entry: entry)
        }
        if var cached = transaction.retrieveItemCacheEntry(id: deviceForYouFeedCacheEntryId())?.get(CachedDeviceForYouFeed.self) {
            cached.plan.candidatesTimestamp = 0
            if let entry = CodableEntry(cached) {
                transaction.putItemCacheEntry(id: deviceForYouFeedCacheEntryId(), entry: entry)
            }
        }
    }
    |> ignoreValues
}

/// A vote on a device-built For you post, kept on the device (`DeviceFeedPreferences`).
func _internal_recordDeviceFeedVote(account: Account, id: MessageId, like: Bool) -> Signal<Never, NoError> {
    return account.postbox.transaction { transaction -> Void in
        let current = transaction.retrieveItemCacheEntry(id: deviceFeedPreferencesEntryId())?.get(DeviceFeedPreferences.self) ?? .empty
        if let entry = CodableEntry(current.voting(channelId: id.peerId, like: like)) {
            transaction.putItemCacheEntry(id: deviceFeedPreferencesEntryId(), entry: entry)
        }
    }
    |> ignoreValues
}

/// Search without the server's feed: the subscribed channels' posts (`messages.searchGlobal`, broadcasts only), newest
/// first, stored as the feed's are. nil on a network error.
func _internal_searchDeviceFeedPosts(account: Account, query: String, limit: Int32) -> Signal<[EngineFeedEntry]?, NoError> {
    return account.network.request(Api.functions.messages.searchGlobal(flags: 1 << 1, folderId: nil, community: nil, q: query, filter: .inputMessagesFilterEmpty, minDate: 0, maxDate: Int32.max - 1, offsetRate: 0, offsetPeer: .inputPeerEmpty, offsetId: 0, limit: limit), automaticFloodWait: false)
    |> map(Optional.init)
    |> `catch` { error -> Signal<Api.messages.Messages?, NoError> in
        Logger.shared.log("DeviceForYouFeed", "searchGlobal: \(error.errorDescription ?? "error")")
        return .single(nil)
    }
    |> mapToSignal { result -> Signal<[EngineFeedEntry]?, NoError> in
        guard let result else {
            return .single(nil)
        }
        guard let contents = apiMessagesContents(result) else {
            return .single([])
        }
        return account.postbox.transaction { transaction -> [EngineFeedEntry]? in
            let stored = storeFeedMessages(transaction: transaction, accountPeerId: account.peerId, messages: contents.messages, chats: contents.chats, users: contents.users)
            return groupFeedMessages(stored).sorted(by: { $0.position > $1.position })
        }
    }
}

/// The channel list built anew: the general recommendations and each seed's (a liked channel's list counts twice),
/// without the subscribed and hidden channels. nil when every request failed.
private func buildDeviceForYouPlan(account: Account) -> Signal<DeviceForYouPlan?, NoError> {
    return combineLatest(deviceFeedSubscribedChannels(postbox: account.postbox, accountPeerId: account.peerId), deviceFeedPreferences(postbox: account.postbox))
    |> take(1)
    |> mapToSignal { subscribed, preferences -> Signal<DeviceForYouPlan?, NoError> in
        let liked = preferences.likedChannelIds.reversed().map(PeerId.init)
        let hidden = Set(preferences.hiddenChannelIds.map(PeerId.init))
        let ranking = DeviceForYouRanking(mix: preferences.mix)
        var seeds: [(PeerId, Double)] = []
        for id in liked where seeds.count < deviceForYouSeedLimit && !hidden.contains(id) {
            seeds.append((id, 2.0 * ranking.seedListWeight))
        }
        for id in subscribed where seeds.count < deviceForYouSeedLimit && !hidden.contains(id) && !seeds.contains(where: { $0.0 == id }) {
            seeds.append((id, ranking.seedListWeight))
        }
        let generalWeight = ranking.generalListWeight
        let requests: [Signal<(Double, [PeerId]?), NoError>] = [requestDeviceFeedRecommendations(account: account, seed: nil) |> map { (generalWeight, $0) }] + seeds.map { seed -> Signal<(Double, [PeerId]?), NoError> in
            let weight = seed.1
            return requestDeviceFeedRecommendations(account: account, seed: seed.0) |> map { (weight, $0) }
        }
        return combineLatest(requests)
        |> take(1)
        |> map { results -> DeviceForYouPlan? in
            let lists = results.compactMap { result -> (weight: Double, channelIds: [PeerId])? in
                return result.1.map { (result.0, $0) }
            }
            if lists.isEmpty {
                return nil
            }
            let candidates = deviceForYouRankCandidates(lists: lists, excluded: Set(subscribed).union(hidden))
            Logger.shared.log("DeviceForYouFeed", "built \(candidates.count) channels from \(lists.count) of \(results.count) lists")
            return DeviceForYouPlan(candidateIds: candidates.map { $0.toInt64() }, cursor: 0, candidatesTimestamp: deviceFeedNow(), expandedIds: seeds.map { $0.0.toInt64() })
        }
    }
}

/// The list extended at its end by the recommendations of up to `deviceForYouExpansionSeeds` channels not asked
/// before, visited ones first. Unchanged when there are none or nothing new comes back.
private func extendDeviceForYouPlan(account: Account, plan: DeviceForYouPlan, excluded: Set<PeerId>) -> Signal<DeviceForYouPlan, NoError> {
    let expanded = Set(plan.expandedIds)
    let seeds = Array(plan.candidateIds.filter { !expanded.contains($0) }.prefix(deviceForYouExpansionSeeds)).map(PeerId.init)
    if seeds.isEmpty {
        return .single(plan)
    }
    return combineLatest(seeds.map { requestDeviceFeedRecommendations(account: account, seed: $0) })
    |> take(1)
    |> map { results -> DeviceForYouPlan in
        var plan = plan
        plan.expandedIds.append(contentsOf: seeds.map { $0.toInt64() })
        let known = Set(plan.candidateIds.map(PeerId.init)).union(excluded)
        let added = deviceForYouRankCandidates(lists: results.compactMap { ids -> (weight: Double, channelIds: [PeerId])? in ids.map { (1.0, $0) } }, excluded: known)
        plan.candidateIds.append(contentsOf: added.map { $0.toInt64() })
        Logger.shared.log("DeviceForYouFeed", "extended by \(added.count) channels from \(seeds.count) seeds")
        return plan
    }
}

/// Reads channels from the plan's cursor until the batch has enough picks, extending the list once at its end.
private func collectDeviceForYouPicks(account: Account, plan: DeviceForYouPlan, excluded: Set<PeerId>, shown: Set<MessageId>, ranking: DeviceForYouRanking, picks: [DeviceForYouPick], channelsRead: Int, didExtend: Bool) -> Signal<(DeviceForYouPlan, [DeviceForYouPick]), NoError> {
    if picks.count >= deviceForYouMinimumBatchPicks || channelsRead >= deviceForYouMaxChannelsPerBatch {
        return .single((plan, picks))
    }
    if Int(plan.cursor) >= plan.candidateIds.count {
        if didExtend {
            return .single((plan, picks))
        }
        return extendDeviceForYouPlan(account: account, plan: plan, excluded: excluded)
        |> mapToSignal { extended -> Signal<(DeviceForYouPlan, [DeviceForYouPick]), NoError> in
            return collectDeviceForYouPicks(account: account, plan: extended, excluded: excluded, shown: shown, ranking: ranking, picks: picks, channelsRead: channelsRead, didExtend: true)
        }
    }
    let start = Int(plan.cursor)
    let end = min(plan.candidateIds.count, start + deviceForYouChannelsPerStep)
    var next = plan
    next.cursor = Int32(end)
    let channels = plan.candidateIds[start ..< end].map(PeerId.init).filter { !excluded.contains($0) }
    if channels.isEmpty {
        return collectDeviceForYouPicks(account: account, plan: next, excluded: excluded, shown: shown, ranking: ranking, picks: picks, channelsRead: channelsRead, didExtend: didExtend)
    }
    return combineLatest(channels.map { fetchDeviceFeedChannelPosts(account: account, peerId: $0) })
    |> take(1)
    |> mapToSignal { lists -> Signal<(DeviceForYouPlan, [DeviceForYouPick]), NoError> in
        let now = deviceFeedNow()
        var picks = picks
        for posts in lists {
            picks.append(contentsOf: deviceForYouChannelPicks(posts, now: now, shown: shown, limit: deviceForYouPicksPerChannel, ranking: ranking))
        }
        return collectDeviceForYouPicks(account: account, plan: next, excluded: excluded, shown: shown, ranking: ranking, picks: picks, channelsRead: channelsRead + channels.count, didExtend: didExtend)
    }
}

/// One batch: the plan (built anew when `rebuild`, read from its start when `fromStart`) and its picks, interleaved.
/// nil when the plan had to be built and could not be.
private func fetchDeviceForYouBatch(account: Account, plan: DeviceForYouPlan, rebuild: Bool, fromStart: Bool, shown: Set<MessageId>) -> Signal<(DeviceForYouPlan, [DeviceForYouPick])?, NoError> {
    let planSignal: Signal<DeviceForYouPlan?, NoError>
    if rebuild {
        planSignal = buildDeviceForYouPlan(account: account)
    } else {
        var plan = plan
        if fromStart {
            plan.cursor = 0
        }
        planSignal = .single(plan)
    }
    return combineLatest(planSignal, deviceFeedSubscribedChannels(postbox: account.postbox, accountPeerId: account.peerId), deviceFeedPreferences(postbox: account.postbox))
    |> take(1)
    |> mapToSignal { plan, subscribed, preferences -> Signal<(DeviceForYouPlan, [DeviceForYouPick])?, NoError> in
        guard let plan else {
            return .single(nil)
        }
        let excluded = Set(subscribed).union(preferences.hiddenChannelIds.map(PeerId.init))
        let ranking = DeviceForYouRanking(mix: preferences.mix)
        return collectDeviceForYouPicks(account: account, plan: plan, excluded: excluded, shown: shown, ranking: ranking, picks: [], channelsRead: 0, didExtend: false)
        |> map { plan, picks -> (DeviceForYouPlan, [DeviceForYouPick])? in
            Logger.shared.log("DeviceForYouFeed", "batch: \(picks.count) posts, at \(plan.cursor) of \(plan.candidateIds.count) channels")
            return (plan, deviceForYouInterleave(picks))
        }
    }
}

final class DeviceForYouFeedContextImpl: ForYouFeedContextSource {
    private let queue: Queue
    private let account: Account

    private var state = ForYouFeedContext.State(items: [], isLoadingMore: false, isRefreshing: false, isExhausted: false, hasError: false, didLoadSnapshot: false)
    private let statePromise = Promise<ForYouFeedContext.State>()
    private var plan = DeviceForYouPlan.empty
    private var shownMessageIds: [MessageId] = []
    private var shown = Set<MessageId>()

    private let cacheDisposable = MetaDisposable()
    private let loadMoreDisposable = MetaDisposable()
    private let refreshDisposable = MetaDisposable()
    private let hold: FeedRequestHold

    var stateSignal: Signal<ForYouFeedContext.State, NoError> {
        return self.statePromise.get()
    }

    init(queue: Queue, account: Account, requestsHeld: Bool) {
        self.queue = queue
        self.account = account
        self.hold = FeedRequestHold(isHeld: requestsHeld)
        self.pushState()

        let entryId = deviceForYouFeedCacheEntryId()
        self.cacheDisposable.set((account.postbox.transaction { transaction -> CachedDeviceForYouFeed? in
            return transaction.retrieveItemCacheEntry(id: entryId)?.get(CachedDeviceForYouFeed.self)
        }
        |> deliverOn(queue)).start(next: { [weak self] cached in
            guard let self else {
                return
            }
            if let cached {
                self.state.items = cached.items
                self.plan = cached.plan
                self.shownMessageIds = cached.shownMessageIds
                self.shown = Set(cached.shownMessageIds)
            }
            self.state.didLoadSnapshot = true
            self.pushState()
            if self.state.items.isEmpty {
                self.loadMore()
            }
        }))
    }

    deinit {
        self.cacheDisposable.dispose()
        self.loadMoreDisposable.dispose()
        self.refreshDisposable.dispose()
    }

    private func pushState() {
        self.statePromise.set(.single(self.state))
    }

    func loadMore() {
        if self.hold.keepIfHeld({ [weak self] in self?.loadMore() }) {
            return
        }
        guard self.state.didLoadSnapshot, !self.state.isLoadingMore, !self.state.isRefreshing, !self.state.isExhausted else {
            return
        }
        self.state.isLoadingMore = true
        self.state.hasError = false
        self.pushState()
        self.loadMoreDisposable.set((fetchDeviceForYouBatch(account: self.account, plan: self.plan, rebuild: self.plan.isStale(now: deviceFeedNow()), fromStart: false, shown: self.shown)
        |> deliverOn(self.queue)).start(next: { [weak self] result in
            guard let self else {
                return
            }
            self.state.isLoadingMore = false
            guard let result else {
                self.state.hasError = true
                self.pushState()
                return
            }
            let (plan, picks) = result
            self.plan = plan
            self.noteShown(picks)
            let updated = appendingForYouBatch(self.state.items, deviceForYouItems(picks))
            if forYouPostCount(updated) == forYouPostCount(self.state.items) {
                self.state.isExhausted = true
            }
            self.state.items = updated
            self.pushState()
            self.persist()
        }))
    }

    func mixChanged() {
        self.plan.candidatesTimestamp = 0
    }

    func refresh() {
        if self.hold.keepIfHeld({ [weak self] in self?.refresh() }) {
            return
        }
        guard self.state.didLoadSnapshot, !self.state.isRefreshing else {
            return
        }
        self.state.isRefreshing = true
        self.state.hasError = false
        self.pushState()
        self.refreshDisposable.set((fetchDeviceForYouBatch(account: self.account, plan: self.plan, rebuild: self.plan.isStale(now: deviceFeedNow()), fromStart: true, shown: self.shown)
        |> deliverOn(self.queue)).start(next: { [weak self] result in
            guard let self else {
                return
            }
            self.state.isRefreshing = false
            guard let result else {
                self.pushState()
                return
            }
            let (plan, picks) = result
            self.plan = plan
            self.noteShown(picks)
            self.state.items = prependingForYouBatch(self.state.items, deviceForYouItems(picks))
            self.state.isExhausted = false
            self.pushState()
            self.persist()
        }))
    }

    func releaseRequests() {
        self.hold.release()
    }

    private func noteShown(_ picks: [DeviceForYouPick]) {
        for pick in picks {
            for message in pick.messages where !self.shown.contains(message.id) {
                self.shown.insert(message.id)
                self.shownMessageIds.append(message.id)
            }
        }
        if self.shownMessageIds.count > deviceForYouShownLimit {
            let dropped = self.shownMessageIds.prefix(self.shownMessageIds.count - deviceForYouShownLimit)
            for id in dropped {
                self.shown.remove(id)
            }
            self.shownMessageIds.removeFirst(dropped.count)
        }
    }

    private func persist() {
        let cached = CachedDeviceForYouFeed(items: forYouSnapshotItems(self.state.items, maxItems: deviceForYouSnapshotLimit), plan: self.plan, shownMessageIds: self.shownMessageIds)
        let entryId = deviceForYouFeedCacheEntryId()
        let _ = self.account.postbox.transaction({ transaction -> Void in
            if let entry = CodableEntry(cached) {
                transaction.putItemCacheEntry(id: entryId, entry: entry)
            }
        }).start()
    }
}
