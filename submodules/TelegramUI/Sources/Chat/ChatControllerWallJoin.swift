import Foundation
import UIKit
import SwiftSignalKit
import Display
import TelegramCore
import AccountContext
import PresentationDataUtils
import UndoUI
import OldChannelsController

extension ChatControllerImpl {
    /// Soneta's Wall (an interactive embedded chat of a public group): Telegram lets only members post, so a post from
    /// someone who has not joined the group joins it first and then goes out, in one action, as on Android. Posts made
    /// while the join is under way wait for the same join; a failed join drops them (its error is shown).
    /// Anywhere else, and for a member, `signal` is returned as it is.
    func wallJoinGate<T>(_ signal: Signal<T, NoError>) -> Signal<T, NoError> {
        guard let peerId = self.chatLocation.peerId, wallPostJoinsGroup(self.presentationInterfaceState) else {
            return signal
        }
        let join: Signal<Bool, NoError>
        if let current = self.wallJoin {
            join = current
        } else {
            let result = Promise<Bool>()
            result.set(self.context.peerChannelMemberCategoriesContextsManager.join(engine: self.context.engine, peerId: peerId, hash: nil)
            |> deliverOnMainQueue
            |> map { [weak self] result -> Bool in
                if case let .webView(webView) = result {
                    // The group asks for its own page first: the post cannot go out now.
                    if let self, let peer = self.presentationInterfaceState.renderedPeer?.peer {
                        self.context.sharedContext.openJoinChatWebView(context: self.context, parentController: self, updatedPresentationData: self.updatedPresentationData, webView: webView, chatTitle: EnginePeer(peer).compactDisplayTitle)
                    }
                    return false
                }
                return true
            }
            |> `catch` { [weak self] error -> Signal<Bool, NoError> in
                Queue.mainQueue().async {
                    self?.presentWallJoinError(error)
                }
                return .single(false)
            })
            join = result.get()
            |> take(1)
            |> deliverOnMainQueue
            |> beforeNext { [weak self] joined in
                // A joined group needs no join again; a failed one may be tried with the next post.
                if !joined {
                    self?.wallJoin = nil
                }
            }
            self.wallJoin = join
        }
        return join
        |> mapToSignal { joined -> Signal<T, NoError> in
            return joined ? signal : .complete()
        }
    }

    private func presentWallJoinError(_ error: JoinChannelError) {
        let presentationData = self.presentationData
        let text: String
        switch error {
        case .inviteRequestSent:
            self.present(UndoOverlayController(presentationData: presentationData, content: .inviteRequestSent(title: presentationData.strings.Group_RequestToJoinSent, text: presentationData.strings.Group_RequestToJoinSentDescriptionGroup), elevatedLayout: true, animateInAsReplacement: false, action: { _ in return false }), in: .window(.root))
            return
        case .tooMuchJoined:
            self.push(oldChannelsController(context: self.context, intent: .join))
            return
        case .tooMuchUsers:
            text = presentationData.strings.Conversation_UsersTooMuchError
        case .generic:
            text = presentationData.strings.Channel_ErrorAccessDenied
        }
        self.present(textAlertController(context: self.context, title: nil, text: text, actions: [TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})]), in: .window(.root))
    }
}
