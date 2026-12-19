import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import AccountContext
import UndoUI
import OverlayStatusController
import ProfileWallModel

// MARK: - Edit Profile's Wall row

/// The Wall row of Edit Profile (Android's `BUTTON_WALL`): the Wall the bio names, a setup to finish, or Add Wall.
public struct ProfileWallEditRow {
    public let title: String
    public let label: String
}

public func profileWallEditRow(context: AccountContext, about: String?, strings: PresentationStrings) -> ProfileWallEditRow {
    if let address = ProfileWallLink.parse(about) {
        return ProfileWallEditRow(title: strings.ProfileWall_Title, label: "t.me/\(address)")
    } else if ProfileWallSetup.hasPending(context: context) {
        return ProfileWallEditRow(title: strings.WallSetup_Resume, label: "")
    } else {
        return ProfileWallEditRow(title: strings.WallSetup_Add, label: "")
    }
}

/// What the Wall row does: with a Wall, offers to disable it; with a setup left pending, resumes it; otherwise lists
/// the user's public groups, with creating a new one. `about` is the bio as saved; `hasUnsavedBio` refuses to start
/// while the bio field holds an edit (the setup writes the bio). `updated` receives the bio the server now has.
public func openProfileWallSetup(context: AccountContext, about: String?, hasUnsavedBio: Bool, navigationController: NavigationController, updated: @escaping (String) -> Void) {
    if ProfileWallSetup.isRunning(context: context) {
        return
    }
    guard let host = navigationController.topViewController as? ViewController else {
        return
    }
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let flow = ProfileWallFlow(context: context, host: host, navigationController: navigationController, updated: updated)

    if ProfileWallLink.hasLink(about) {
        host.present(textAlertController(context: context, title: presentationData.strings.WallSetup_Disable, text: presentationData.strings.WallSetup_DisableInfo, actions: [
            TextAlertAction(type: .genericAction, title: presentationData.strings.Common_Cancel, action: {}),
            TextAlertAction(type: .destructiveAction, title: presentationData.strings.WallSetup_Disable, action: {
                flow.run(originalAbout: about) { setup in
                    setup.disable()
                }
            })
        ]), in: .window(.root))
        return
    }
    if hasUnsavedBio {
        flow.toast(presentationData.strings.WallSetup_SaveFirst)
        return
    }
    if ProfileWallSetup.hasPending(context: context) {
        navigationController.pushViewController(profileWallCreateScreen(context: context, about: about, flow: flow))
    } else {
        navigationController.pushViewController(profileWallChooseScreen(context: context, about: about, flow: flow))
    }
}

/// One run of the setup from Edit Profile: the progress while it runs, and on its end the screens it pushed closed and
/// its message shown where it started.
private final class ProfileWallFlow {
    let context: AccountContext
    weak var host: ViewController?
    weak var navigationController: NavigationController?
    let updated: (String) -> Void
    private var setup: ProfileWallSetup?
    private weak var progress: ViewController?

    init(context: AccountContext, host: ViewController, navigationController: NavigationController, updated: @escaping (String) -> Void) {
        self.context = context
        self.host = host
        self.navigationController = navigationController
        self.updated = updated
    }

    func toast(_ text: String, success: Bool = false) {
        let presentationData = self.context.sharedContext.currentPresentationData.with { $0 }
        let content: UndoOverlayContent
        if success {
            content = .actionSucceeded(title: nil, text: text, cancel: nil, destructive: false)
        } else {
            content = .info(title: nil, text: text, timeout: nil, customUndoText: nil)
        }
        self.host?.present(UndoOverlayController(presentationData: presentationData, content: content, elevatedLayout: false, action: { _ in return false }), in: .current)
    }

    /// Starts a setup and shows its progress; `start` returns a validation message for the form, if any.
    @discardableResult
    func run(originalAbout: String?, start: (ProfileWallSetup) -> String?) -> String? {
        let setup = ProfileWallSetup(context: self.context, originalAbout: originalAbout, completion: { [weak self] outcome in
            self?.finished(outcome)
        })
        if let message = start(setup) {
            return message
        }
        if !ProfileWallSetup.isRunning(context: self.context) {
            // `attach` refused at once (its completion already ran).
            return nil
        }
        self.setup = setup
        let presentationData = self.context.sharedContext.currentPresentationData.with { $0 }
        let progress = OverlayStatusController(theme: presentationData.theme, type: .loading(cancelled: nil))
        self.progress = progress
        self.host?.present(progress, in: .window(.root))
        return nil
    }

    func run(originalAbout: String?, start: (ProfileWallSetup) -> Void) {
        self.run(originalAbout: originalAbout, start: { setup -> String? in
            start(setup)
            return nil
        })
    }

    private func finished(_ outcome: ProfileWallSetup.Outcome) {
        self.progress?.dismiss()
        self.progress = nil
        self.setup = nil
        switch outcome {
        case let .done(about, message):
            self.updated(about)
            if let host = self.host, let navigationController = self.navigationController {
                let _ = navigationController.popToViewController(host, animated: true)
            }
            self.toast(message, success: true)
        case let .failed(message, about):
            if let about {
                // The bio changed elsewhere: Edit Profile shows it, for the user to look at before trying again.
                self.updated(about)
                if let host = self.host, let navigationController = self.navigationController {
                    let _ = navigationController.popToViewController(host, animated: true)
                }
            }
            self.toast(message)
        }
    }
}

// MARK: - Choose a group

private final class ProfileWallChooseArguments {
    let choose: (EnginePeer) -> Void
    let createNew: () -> Void

    init(choose: @escaping (EnginePeer) -> Void, createNew: @escaping () -> Void) {
        self.choose = choose
        self.createNew = createNew
    }
}

private enum ProfileWallChooseEntry: ItemListNodeEntry {
    case header(String)
    case group(Int, EnginePeer)
    case empty(String)
    case createNew(String)
    case info(String)

    var section: ItemListSectionId {
        switch self {
        case .header, .group, .empty:
            return 0
        case .createNew, .info:
            return 1
        }
    }

    var stableId: Int {
        switch self {
        case .header:
            return 0
        case let .group(index, _):
            return 1 + index
        case .empty:
            return 100000
        case .createNew:
            return 100001
        case .info:
            return 100002
        }
    }

    static func ==(lhs: ProfileWallChooseEntry, rhs: ProfileWallChooseEntry) -> Bool {
        switch lhs {
        case let .header(text):
            if case .header(text) = rhs { return true }
            return false
        case let .group(index, peer):
            if case .group(index, peer) = rhs { return true }
            return false
        case let .empty(text):
            if case .empty(text) = rhs { return true }
            return false
        case let .createNew(text):
            if case .createNew(text) = rhs { return true }
            return false
        case let .info(text):
            if case .info(text) = rhs { return true }
            return false
        }
    }

    static func <(lhs: ProfileWallChooseEntry, rhs: ProfileWallChooseEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! ProfileWallChooseArguments
        switch self {
        case let .header(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .group(_, peer):
            return ItemListDisclosureItem(presentationData: presentationData, title: peer.compactDisplayTitle, label: peer.addressName.flatMap { "t.me/\($0)" } ?? "", sectionId: self.section, style: .blocks, disclosureStyle: .none, action: {
                arguments.choose(peer)
            })
        case let .empty(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .createNew(text):
            return ItemListActionItem(presentationData: presentationData, title: text, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.createNew()
            })
        case let .info(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

/// The public groups the user created (Android's `ChooseWallFragment`: not forums), each linkable as the Wall.
private func profileWallChooseScreen(context: AccountContext, about: String?, flow: ProfileWallFlow) -> ViewController {
    var pushImpl: ((ViewController) -> Void)?

    let arguments = ProfileWallChooseArguments(choose: { peer in
        flow.run(originalAbout: about) { setup in
            setup.attach(peer: peer)
        }
    }, createNew: {
        pushImpl?(profileWallCreateScreen(context: context, about: about, flow: flow))
    })

    let groups: Signal<[EnginePeer]?, NoError> = .single(nil)
    |> then(context.engine.peers.adminedPublicChannels(scope: .all)
    |> map { channels -> [EnginePeer]? in
        return channels.compactMap { item -> EnginePeer? in
            guard case let .channel(channel) = item.peer, case .group = channel.info, channel.flags.contains(.isCreator), !channel.flags.contains(.isForum), !channel.flags.contains(.isMonoforum) else {
                return nil
            }
            return item.peer
        }
    })

    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, groups)
    |> map { presentationData, groups -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let strings = presentationData.strings
        var entries: [ProfileWallChooseEntry] = []
        entries.append(.header(strings.WallSetup_Choose.uppercased()))
        if let groups {
            if groups.isEmpty {
                entries.append(.empty(strings.WallSetup_NoGroups))
            }
            for (index, peer) in groups.enumerated() {
                entries.append(.group(index, peer))
            }
        }
        entries.append(.createNew(strings.WallSetup_CreateNew))
        entries.append(.info(strings.WallSetup_ChooseInfo))
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(strings.WallSetup_Add), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, emptyStateItem: groups == nil ? ItemListLoadingIndicatorEmptyStateItem(theme: presentationData.theme) : nil, animateChanges: false)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    pushImpl = { [weak controller] screen in
        controller?.push(screen)
    }
    return controller
}

// MARK: - Create a group

private struct ProfileWallCreateState: Equatable {
    var title: String
    var address: String
    var mode: ProfileWallPostingMode
    var isResume: Bool
    var addressLocked: Bool
}

private final class ProfileWallCreateArguments {
    let updateTitle: (String) -> Void
    let updateAddress: (String) -> Void
    let updateMode: (ProfileWallPostingMode) -> Void

    init(updateTitle: @escaping (String) -> Void, updateAddress: @escaping (String) -> Void, updateMode: @escaping (ProfileWallPostingMode) -> Void) {
        self.updateTitle = updateTitle
        self.updateAddress = updateAddress
        self.updateMode = updateMode
    }
}

private enum ProfileWallCreateEntry: ItemListNodeEntry {
    case info(String)
    case titleHeader(String)
    case title(String, String, Bool)
    case address(String, Bool)
    case modeHeader(String)
    case mode(ProfileWallPostingMode, String, Bool, Bool)

    var section: ItemListSectionId {
        switch self {
        case .info:
            return 0
        case .titleHeader, .title, .address:
            return 1
        case .modeHeader, .mode:
            return 2
        }
    }

    var stableId: Int {
        switch self {
        case .info:
            return 0
        case .titleHeader:
            return 1
        case .title:
            return 2
        case .address:
            return 3
        case .modeHeader:
            return 4
        case let .mode(mode, _, _, _):
            return 5 + Int(mode.rawValue)
        }
    }

    static func ==(lhs: ProfileWallCreateEntry, rhs: ProfileWallCreateEntry) -> Bool {
        switch lhs {
        case let .info(text):
            if case .info(text) = rhs { return true }
            return false
        case let .titleHeader(text):
            if case .titleHeader(text) = rhs { return true }
            return false
        case let .title(placeholder, text, enabled):
            if case .title(placeholder, text, enabled) = rhs { return true }
            return false
        case let .address(text, enabled):
            if case .address(text, enabled) = rhs { return true }
            return false
        case let .modeHeader(text):
            if case .modeHeader(text) = rhs { return true }
            return false
        case let .mode(mode, text, checked, enabled):
            if case .mode(mode, text, checked, enabled) = rhs { return true }
            return false
        }
    }

    static func <(lhs: ProfileWallCreateEntry, rhs: ProfileWallCreateEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! ProfileWallCreateArguments
        switch self {
        case let .info(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .titleHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .title(placeholder, text, enabled):
            return ItemListSingleLineInputItem(presentationData: presentationData, title: NSAttributedString(), text: text, placeholder: placeholder, maxLength: 128, enabled: enabled, sectionId: self.section, textUpdated: { value in
                arguments.updateTitle(value)
            }, action: {})
        case let .address(text, enabled):
            return ItemListSingleLineInputItem(presentationData: presentationData, title: NSAttributedString(string: "t.me/", textColor: presentationData.theme.list.itemPrimaryTextColor), text: text, placeholder: "", type: .username, maxLength: 32, enabled: enabled, sectionId: self.section, textUpdated: { value in
                arguments.updateAddress(value)
            }, action: {})
        case let .modeHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .mode(mode, text, checked, enabled):
            return ItemListCheckboxItem(presentationData: presentationData, title: text, style: .left, checked: checked, enabled: enabled, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.updateMode(mode)
            })
        }
    }
}

/// A new Wall group: its name, its public address and who may write (Android's setup dialog). With a setup left
/// pending, the group exists: only what it still needs can be changed.
private func profileWallCreateScreen(context: AccountContext, about: String?, flow: ProfileWallFlow) -> ViewController {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let pending = ProfileWallPendingSetup.get(accountPeerId: context.account.peerId)

    let initialState: ProfileWallCreateState
    if let pending {
        initialState = ProfileWallCreateState(title: pending.title, address: pending.address, mode: pending.postingMode, isResume: true, addressLocked: pending.isPublic)
    } else {
        initialState = ProfileWallCreateState(title: "", address: "", mode: .everyone, isResume: false, addressLocked: false)
    }
    let statePromise = ValuePromise(initialState, ignoreRepeated: true)
    let stateValue = Atomic(value: initialState)
    let updateState: ((ProfileWallCreateState) -> ProfileWallCreateState) -> Void = { f in
        statePromise.set(stateValue.modify { f($0) })
    }

    if pending == nil {
        // The suggested name and address, from the account (Android: "<first name> · Wall", "<username>_wall").
        let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: context.account.peerId))
        |> deliverOnMainQueue).start(next: { peer in
            guard let peer else {
                return
            }
            var firstName = ""
            if case let .user(user) = peer {
                firstName = user.firstName ?? ""
            }
            let title = firstName.isEmpty ? presentationData.strings.ProfileWall_Title : "\(firstName) · \(presentationData.strings.ProfileWall_Title)"
            let address = ProfileWallLink.suggestedAddress(publicUsername: peer.addressName)
            updateState { state in
                var state = state
                if state.title.isEmpty {
                    state.title = title
                }
                if state.address.isEmpty {
                    state.address = address
                }
                return state
            }
        })
    }

    let arguments = ProfileWallCreateArguments(updateTitle: { value in
        updateState { state in
            var state = state
            state.title = value
            return state
        }
    }, updateAddress: { value in
        updateState { state in
            var state = state
            state.address = value
            return state
        }
    }, updateMode: { mode in
        updateState { state in
            var state = state
            state.mode = mode
            return state
        }
    })

    var presentAlertImpl: ((String) -> Void)?

    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, statePromise.get())
    |> map { presentationData, state -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let strings = presentationData.strings
        let rightButton = ItemListNavigationButton(content: .text(state.isResume ? strings.WallSetup_Continue : strings.Common_Create), style: .bold, enabled: !state.title.isEmpty && !state.address.isEmpty, action: {
            let state = stateValue.with { $0 }
            if let message = flow.run(originalAbout: about, start: { setup -> String? in
                return setup.create(title: state.title, address: state.address, mode: state.mode)
            }) {
                presentAlertImpl?(message)
            }
        })

        var entries: [ProfileWallCreateEntry] = []
        entries.append(.info(state.isResume ? strings.WallSetup_RetryInfo : strings.WallSetup_Info))
        entries.append(.titleHeader(strings.WallSetup_GroupName.uppercased()))
        entries.append(.title(strings.WallSetup_GroupName, state.title, !state.isResume))
        entries.append(.address(state.address, !state.addressLocked))
        entries.append(.modeHeader(strings.WallSetup_WhoCanWrite.uppercased()))
        let modeTitles: [(ProfileWallPostingMode, String)] = [
            (.everyone, strings.WallSetup_Everyone),
            (.members, strings.WallSetup_Members),
            (.admins, strings.WallSetup_Admins)
        ]
        for (mode, title) in modeTitles {
            entries.append(.mode(mode, title, state.mode == mode, !state.isResume))
        }

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(state.isResume ? strings.WallSetup_Resume : strings.WallSetup_Create), leftNavigationButton: nil, rightNavigationButton: rightButton, backNavigationButton: ItemListBackButton(title: strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: false)
        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    presentAlertImpl = { [weak controller] message in
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        controller?.present(textAlertController(context: context, title: nil, text: message, actions: [TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})]), in: .window(.root))
    }
    return controller
}
