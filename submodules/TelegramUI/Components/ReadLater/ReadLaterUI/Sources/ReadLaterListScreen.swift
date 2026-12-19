import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext
import ReadLaterModel

private final class ReadLaterListArguments {
    let context: AccountContext
    let open: (ReadLaterEntry) -> Void
    let toggleRead: (ReadLaterEntry) -> Void
    let remove: (ReadLaterEntry) -> Void

    init(context: AccountContext, open: @escaping (ReadLaterEntry) -> Void, toggleRead: @escaping (ReadLaterEntry) -> Void, remove: @escaping (ReadLaterEntry) -> Void) {
        self.context = context
        self.open = open
        self.toggleRead = toggleRead
        self.remove = remove
    }
}

private enum ReadLaterListSection: Int32 {
    case info
    case unread
    case read
}

private enum ReadLaterListEntry: ItemListNodeEntry {
    case empty(String)
    case header(ReadLaterListSection, String)
    case entry(ReadLaterListSection, Int, ReadLaterEntry, EnginePeer?)

    var section: ItemListSectionId {
        switch self {
        case .empty:
            return ReadLaterListSection.info.rawValue
        case let .header(section, _), let .entry(section, _, _, _):
            return section.rawValue
        }
    }

    var stableId: Int64 {
        switch self {
        case .empty:
            return 0
        case let .header(section, _):
            return Int64(section.rawValue) << 32
        case let .entry(section, index, _, _):
            return (Int64(section.rawValue) << 32) + 1 + Int64(index)
        }
    }

    static func ==(lhs: ReadLaterListEntry, rhs: ReadLaterListEntry) -> Bool {
        switch lhs {
        case let .empty(text):
            if case .empty(text) = rhs {
                return true
            }
            return false
        case let .header(section, text):
            if case .header(section, text) = rhs {
                return true
            }
            return false
        case let .entry(section, index, entry, peer):
            if case .entry(section, index, entry, peer) = rhs {
                return true
            }
            return false
        }
    }

    static func <(lhs: ReadLaterListEntry, rhs: ReadLaterListEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! ReadLaterListArguments
        switch self {
        case let .empty(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .header(_, text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .entry(_, _, entry, peer):
            return ReadLaterListItem(presentationData: presentationData, context: arguments.context, entry: entry, peer: peer, sectionId: self.section, action: {
                arguments.open(entry)
            }, toggleRead: {
                arguments.toggleRead(entry)
            }, remove: {
                arguments.remove(entry)
            })
        }
    }
}

private func readLaterListEntries(state: ReadLaterState, peers: [EnginePeer.Id: EnginePeer], strings: PresentationStrings) -> [ReadLaterListEntry] {
    var entries: [ReadLaterListEntry] = []
    let sections = state.sections
    if sections.unread.isEmpty && sections.read.isEmpty {
        entries.append(.empty(strings.ReadLater_Empty))
        return entries
    }
    if !sections.unread.isEmpty {
        entries.append(.header(.unread, strings.ReadLater_Unread.uppercased()))
        for (index, entry) in sections.unread.enumerated() {
            entries.append(.entry(.unread, index, entry, peers[EnginePeer.Id(entry.peerId)]))
        }
    }
    if !sections.read.isEmpty {
        entries.append(.header(.read, strings.ReadLater_Read.uppercased()))
        for (index, entry) in sections.read.enumerated() {
            entries.append(.entry(.read, index, entry, peers[EnginePeer.Id(entry.peerId)]))
        }
    }
    return entries
}

/// Read Later's list: unread then read, each the latest saved first. A tap opens the reader and marks the entry read;
/// a swipe marks it read or unread, or removes it.
public func readLaterListScreen(context: AccountContext) -> ViewController {
    let store = ReadLaterStore.shared(context: context)
    var pushImpl: ((ViewController) -> Void)?

    let arguments = ReadLaterListArguments(context: context, open: { entry in
        pushImpl?(ReadLaterReaderScreen(context: context, entry: entry))
        if !entry.isRead {
            // After the push has started, so the row does not jump to Read under the opening reader.
            Queue.mainQueue().after(0.4, {
                store.setRead(entry.key, true)
            })
        }
    }, toggleRead: { entry in
        store.setRead(entry.key, !entry.isRead)
    }, remove: { entry in
        store.remove(entry.key)
    })

    let peers: Signal<[EnginePeer.Id: EnginePeer], NoError> = store.stateSignal
    |> map { state -> Set<EnginePeer.Id> in
        return Set(state.entries.map { EnginePeer.Id($0.peerId) })
    }
    |> distinctUntilChanged
    |> mapToSignal { peerIds -> Signal<[EnginePeer.Id: EnginePeer], NoError> in
        return context.engine.data.subscribe(EngineDataMap(peerIds.map(TelegramEngine.EngineData.Item.Peer.Peer.init(id:))))
        |> map { peers -> [EnginePeer.Id: EnginePeer] in
            var result: [EnginePeer.Id: EnginePeer] = [:]
            for (id, peer) in peers {
                if let peer {
                    result[id] = peer
                }
            }
            return result
        }
    }

    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, store.stateSignal, peers)
    |> map { presentationData, state, peers -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(presentationData.strings.ReadLater_Title), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: readLaterListEntries(state: state, peers: peers, strings: presentationData.strings), style: .blocks, animateChanges: true)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    pushImpl = { [weak controller] screen in
        controller?.push(screen)
    }
    return controller
}
