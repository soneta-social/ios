import Foundation
import TelegramCore
import TelegramPresentationData
import AccountContext
import UndoUI
import ReadLaterModel

public extension ReadLaterEntry.Key {
    init(_ id: EngineMessage.Id) {
        self.init(peerId: id.peerId.toInt64(), messageNamespace: id.namespace, messageId: id.id)
    }

    var engineMessageId: EngineMessage.Id {
        return EngineMessage.Id(peerId: EnginePeer.Id(self.peerId), namespace: self.messageNamespace, id: self.messageId)
    }
}

/// Whether a message's text may be kept for later: a sent cloud message with text that its chat lets be copied, and
/// that does not disappear (as Soneta for Android: no secret chats, timers, paid or hidden media, ads).
public func readLaterCanSave(_ message: EngineMessage) -> Bool {
    if message.id.namespace != Namespaces.Message.Cloud || message.id.peerId.namespace == Namespaces.Peer.SecretChat {
        return false
    }
    if message.text.isEmpty || message.adAttribute != nil || message.containsSecretMedia {
        return false
    }
    if message._asMessage().isCopyProtected() {
        return false
    }
    for attribute in message.attributes {
        if attribute is AutoremoveTimeoutMessageAttribute || attribute is AutoclearTimeoutMessageAttribute {
            return false
        }
    }
    for media in message.media {
        if media is TelegramMediaPaidContent {
            return false
        }
    }
    return true
}

/// The styles the reader shows (bold, italic, underline, strikethrough, quotes, code), and spoilers, which it hides.
func readLaterRanges(_ entities: [MessageTextEntity]) -> [ReadLaterRange] {
    var ranges: [ReadLaterRange] = []
    for entity in entities {
        let style: ReadLaterRange.Style
        switch entity.type {
        case .Bold:
            style = .bold
        case .Italic:
            style = .italic
        case .Underline:
            style = .underline
        case .Strikethrough:
            style = .strike
        case .BlockQuote:
            style = .quote
        case .Spoiler:
            style = .spoiler
        case .Code, .Pre:
            style = .code
        default:
            continue
        }
        ranges.append(ReadLaterRange(style: style, start: entity.range.lowerBound, length: entity.range.count))
    }
    return ranges
}

public func readLaterMenuTitle(context: AccountContext, message: EngineMessage, strings: PresentationStrings) -> String {
    return ReadLaterStore.shared(context: context).contains(ReadLaterEntry.Key(message.id)) ? strings.ReadLater_Remove : strings.ReadLater_Add
}

/// Saves the message for later, or takes it out when it is saved: the toast that says which.
public func readLaterToggle(context: AccountContext, message: EngineMessage) -> UndoOverlayContent {
    let store = ReadLaterStore.shared(context: context)
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let strings = presentationData.strings
    let key = ReadLaterEntry.Key(message.id)
    if store.contains(key) {
        store.remove(key)
        return .info(title: nil, text: strings.ReadLater_Removed, timeout: nil, customUndoText: nil)
    }
    var title = ""
    if let peer = message.peers[message.id.peerId] {
        title = EnginePeer(peer).displayTitle(strings: strings, displayOrder: presentationData.nameDisplayOrder)
    }
    let entry = ReadLaterEntry(
        peerId: key.peerId,
        messageNamespace: key.messageNamespace,
        messageId: key.messageId,
        savedAt: Date().timeIntervalSince1970,
        title: title,
        text: message.text,
        isRead: false,
        ranges: readLaterRanges(message.textEntitiesAttribute?.entities ?? [])
    )
    store.store(entry)
    return .info(title: nil, text: strings.ReadLater_Saved, timeout: nil, customUndoText: nil)
}
