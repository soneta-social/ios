import Foundation
import SwiftSignalKit
import TelegramCore
import AccountContext
import ProfileWallModel

/// The group a user's profile shows as its Wall (Soneta 1.3, as Soneta for Android): the public group the bio names
/// with "Wall: t.me/<address>", when that user created it. A group that does not resolve, is a channel or a forum, or
/// that someone else owns shows no Wall: the link alone is never trusted.
public func profileWallPeer(context: AccountContext, userId: EnginePeer.Id, about: String?) -> Signal<EnginePeer?, NoError> {
    guard let address = ProfileWallLink.parse(about) else {
        return .single(nil)
    }
    return context.engine.peers.resolvePeerByName(name: address, referrer: nil)
    |> mapToSignal { result -> Signal<EnginePeer?, NoError> in
        guard case let .result(peer) = result else {
            return .complete()
        }
        guard let peer, case let .channel(channel) = peer, case .group = channel.info, !channel.flags.contains(.isForum), !channel.flags.contains(.isMonoforum) else {
            return .single(nil)
        }
        if userId == context.account.peerId {
            return .single(channel.flags.contains(.isCreator) ? peer : nil)
        }
        return context.engine.peers.fetchChannelParticipant(peerId: peer.id, participantId: userId)
        |> map { participant -> EnginePeer? in
            if case let .creator(id, _, _)? = participant, id == userId {
                return peer
            }
            return nil
        }
    }
    |> take(1)
}
