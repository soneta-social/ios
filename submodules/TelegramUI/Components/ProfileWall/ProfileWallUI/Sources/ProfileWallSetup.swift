import Foundation
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import ProfileWallModel

/// Who may write on a new Wall (Android's `EVERYONE`, `MEMBERS`, `ADMINS`; the raw values are what a pending setup
/// keeps).
public enum ProfileWallPostingMode: Int32, CaseIterable {
    case everyone = 0
    case members = 1
    case admins = 2
}

/// A Wall group created but not yet linked from the bio, so that setup can be finished later (Android keeps the same
/// facts in its `wallSetup_<user>` preferences). Kept per account on this device.
public struct ProfileWallPendingSetup: Codable, Equatable {
    public var groupId: Int64
    public var title: String
    public var address: String
    public var mode: Int32
    public var isPublic: Bool

    public var postingMode: ProfileWallPostingMode {
        return ProfileWallPostingMode(rawValue: self.mode) ?? .everyone
    }

    private static func key(_ accountPeerId: EnginePeer.Id) -> String {
        return "soneta.wallSetup.\(accountPeerId.toInt64())"
    }

    public static func get(accountPeerId: EnginePeer.Id) -> ProfileWallPendingSetup? {
        guard let data = UserDefaults.standard.data(forKey: ProfileWallPendingSetup.key(accountPeerId)) else {
            return nil
        }
        return try? JSONDecoder().decode(ProfileWallPendingSetup.self, from: data)
    }

    static func set(_ value: ProfileWallPendingSetup?, accountPeerId: EnginePeer.Id) {
        if let value, let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: ProfileWallPendingSetup.key(accountPeerId))
        } else {
            UserDefaults.standard.removeObject(forKey: ProfileWallPendingSetup.key(accountPeerId))
        }
    }
}

/// Creates a Wall group, links a group the user owns, or takes the link out of the bio: Soneta for Android's
/// `ProfileWallSetup`, step for step. The group's settings are made first; its link goes into the bio last, so a bio
/// never names a group that is not ready. The bio is read again before it is written: an edit made meanwhile (on
/// another device) is never overwritten.
public final class ProfileWallSetup {
    public enum Outcome {
        /// The bio now reads `about`; `message` is the confirmation to show.
        case done(about: String, message: String)
        /// Nothing more was done; `about` is the bio as the server has it, when it was read.
        case failed(message: String, about: String?)
    }

    private static var running = Set<EnginePeer.Id>()

    private let context: AccountContext
    private let strings: PresentationStrings
    private let original: String
    private let completion: (Outcome) -> Void
    private let disposable = MetaDisposable()

    private var title = ""
    private var address = ""
    private var about = ""
    private var mode: ProfileWallPostingMode = .everyone
    private var groupId: EnginePeer.Id?
    /// Linking or unlinking only edits the bio: a pending group creation is kept.
    private var creating = true
    private var doneMessage: String

    public static func hasPending(context: AccountContext) -> Bool {
        return ProfileWallPendingSetup.get(accountPeerId: context.account.peerId) != nil
    }

    public static func isRunning(context: AccountContext) -> Bool {
        return ProfileWallSetup.running.contains(context.account.peerId)
    }

    public init(context: AccountContext, originalAbout: String?, completion: @escaping (Outcome) -> Void) {
        self.context = context
        self.strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        self.original = originalAbout ?? ""
        self.completion = completion
        self.doneMessage = self.strings.WallSetup_Done
    }

    deinit {
        self.disposable.dispose()
    }

    private var aboutLimit: Int {
        return Int(self.context.userLimits.maxAboutLength)
    }

    /// A new group (or, with a pending setup, finishing it). Returns a validation message for the form, nil when the
    /// setup started.
    public func create(title: String, address: String, mode: ProfileWallPostingMode) -> String? {
        let resume = ProfileWallSetup.hasPending(context: self.context)
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.address = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.mode = mode
        if self.title.isEmpty {
            return self.strings.WallSetup_GroupName
        }
        if !ProfileWallLink.validAddress(self.address) {
            return self.strings.WallSetup_LinkInvalid
        }
        guard let about = ProfileWallLink.append(self.original, username: self.address, limit: self.aboutLimit) else {
            return self.strings.WallSetup_TooLong
        }
        self.about = about
        guard self.begin() else {
            return nil
        }
        if resume {
            self.readBio { [weak self] in
                self?.loadGroup(verifying: false)
            }
        } else {
            self.readBio { [weak self] in
                self?.createGroup()
            }
        }
        return nil
    }

    /// Links a public group the user created: its settings stay, only its link goes into the bio.
    public func attach(peer: EnginePeer) {
        guard case let .channel(channel) = peer, case .group = channel.info, channel.flags.contains(.isCreator), let addressName = peer.addressName, ProfileWallLink.validAddress(addressName) else {
            self.completion(.failed(message: self.strings.WallSetup_Mismatch, about: nil))
            return
        }
        self.address = addressName.lowercased()
        guard let about = ProfileWallLink.append(self.original, username: self.address, limit: self.aboutLimit) else {
            self.completion(.failed(message: self.strings.WallSetup_TooLong, about: nil))
            return
        }
        self.about = about
        self.creating = false
        if self.begin() {
            self.readBio { [weak self] in
                self?.saveBio()
            }
        }
    }

    /// Takes the Wall link out of the bio. The group and its posts stay in Telegram.
    public func disable() {
        guard let about = ProfileWallLink.remove(self.original) else {
            return
        }
        self.about = about
        self.creating = false
        self.doneMessage = self.strings.WallSetup_Disabled
        if self.begin() {
            self.readBio { [weak self] in
                self?.saveBio()
            }
        }
    }

    private func begin() -> Bool {
        let accountPeerId = self.context.account.peerId
        if ProfileWallSetup.running.contains(accountPeerId) {
            return false
        }
        ProfileWallSetup.running.insert(accountPeerId)
        return true
    }

    private var pending: ProfileWallPendingSetup? {
        get {
            return ProfileWallPendingSetup.get(accountPeerId: self.context.account.peerId)
        }
        set {
            ProfileWallPendingSetup.set(newValue, accountPeerId: self.context.account.peerId)
        }
    }

    private func forget() {
        self.pending = nil
    }

    // MARK: - Steps

    /// The bio as the server has it now: the setup goes on only if nobody changed it since the form opened.
    private func readBio(_ next: @escaping () -> Void) {
        let context = self.context
        let accountPeerId = context.account.peerId
        self.disposable.set((context.engine.peers.fetchAndUpdateCachedPeerData(peerId: accountPeerId)
        |> mapToSignal { _ -> Signal<String?, NoError> in
            return context.engine.data.get(TelegramEngine.EngineData.Item.Peer.AboutText(id: accountPeerId))
            |> map { aboutText -> String? in
                if case let .known(value) = aboutText {
                    return value ?? ""
                }
                return nil
            }
        }
        |> deliverOnMainQueue).start(next: { [weak self] remote in
            guard let self else {
                return
            }
            guard let remote else {
                self.fail(self.strings.Login_UnknownError)
                return
            }
            if remote != self.original {
                if self.creating, let pending = self.pending, pending.isPublic, remote == self.about {
                    // An earlier run linked the group and stopped before it cleared its state.
                    self.forget()
                    self.finish(.done(about: remote, message: self.doneMessage))
                    return
                }
                self.finish(.failed(message: self.strings.WallSetup_Changed, about: remote))
                return
            }
            next()
        }))
    }

    private func createGroup() {
        self.disposable.set((self.context.engine.peers.createSupergroup(title: self.title, description: nil)
        |> deliverOnMainQueue).start(next: { [weak self] peerId in
            guard let self else {
                return
            }
            self.groupId = peerId
            // Kept before any further request: a group made is never lost track of.
            self.pending = ProfileWallPendingSetup(groupId: peerId.toInt64(), title: self.title, address: self.address, mode: self.mode.rawValue, isPublic: false)
            self.checkAddress()
        }, error: { [weak self] error in
            guard let self else {
                return
            }
            switch error {
            case .tooMuchJoined:
                self.fail(self.strings.CreateGroup_ChannelsTooMuch)
            case let .serverProvided(text):
                self.fail(text)
            default:
                self.fail(self.strings.Login_UnknownError)
            }
        }))
    }

    /// A pending group: checked again, since it may have changed or gone since.
    private func loadGroup(verifying: Bool) {
        guard let pending = self.pending else {
            self.fail(self.strings.WallSetup_Mismatch)
            return
        }
        let groupId = EnginePeer.Id(pending.groupId)
        self.groupId = groupId
        let context = self.context
        self.disposable.set((context.engine.peers.fetchAndUpdateCachedPeerData(peerId: groupId)
        |> mapToSignal { _ -> Signal<EnginePeer?, NoError> in
            return context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: groupId))
        }
        |> deliverOnMainQueue).start(next: { [weak self] peer in
            guard let self else {
                return
            }
            guard let peer, case let .channel(channel) = peer, case .group = channel.info, channel.flags.contains(.isCreator), channel.participationStatus == .member else {
                if !verifying {
                    self.forget()
                }
                self.fail(self.strings.WallSetup_Mismatch)
                return
            }
            let addressName = peer.addressName ?? ""
            if addressName.isEmpty && !verifying {
                var pending = pending
                pending.isPublic = false
                self.pending = pending
                self.checkAddress()
            } else if addressName.lowercased() != self.address {
                if !verifying {
                    self.forget()
                }
                self.fail(self.strings.WallSetup_Mismatch)
            } else if self.mode == .admins, !(channel.defaultBannedRights?.flags.contains(.banSendText) ?? false) || !(channel.defaultBannedRights?.flags.contains(.banSendPhotos) ?? false) {
                self.fail(self.strings.WallSetup_Mismatch)
            } else {
                var pending = pending
                pending.isPublic = true
                self.pending = pending
                self.configurePosting(channel: channel)
            }
        }))
    }

    private func checkAddress() {
        guard let groupId = self.groupId else {
            return
        }
        self.disposable.set((self.context.engine.peers.addressNameAvailability(domain: .peer(groupId), name: self.address)
        |> take(1)
        |> deliverOnMainQueue).start(next: { [weak self] availability in
            guard let self else {
                return
            }
            switch availability {
            case .available:
                self.publish()
            case .invalid:
                self.fail(self.strings.WallSetup_LinkInvalid)
            case .taken, .purchaseAvailable:
                self.fail(self.strings.WallSetup_LinkInUse)
            }
        }))
    }

    private func publish() {
        guard let groupId = self.groupId else {
            return
        }
        if var pending = self.pending {
            pending.address = self.address
            self.pending = pending
        }
        if self.mode != .admins {
            self.assignAddress()
            return
        }
        // Posting is closed before an admins-only group becomes public.
        let flags: TelegramChatBannedRightsFlags = [
            .banChangeInfo, .banPinMessages, .banManageTopics,
            .banSendText, .banSendPhotos, .banSendVideos, .banSendFiles, .banSendInstantVideos, .banSendMusic, .banSendVoice,
            .banSendStickers, .banSendGames, .banSendInline, .banSendGifs, .banSendPolls, .banEmbedLinks
        ]
        self.disposable.set((self.context.engine.peers.updateDefaultChannelMemberBannedRights(peerId: groupId, rights: TelegramChatBannedRights(flags: flags, untilDate: Int32.max))
        |> deliverOnMainQueue).start(completed: { [weak self] in
            self?.assignAddress()
        }))
    }

    private func assignAddress() {
        guard let groupId = self.groupId else {
            return
        }
        self.disposable.set((self.context.engine.peers.updateAddressName(domain: .peer(groupId), name: self.address)
        |> deliverOnMainQueue).start(error: { [weak self] _ in
            guard let self else {
                return
            }
            // The server's reasons are not passed on here; the likely one is the limit on public groups.
            self.fail(self.strings.WallSetup_Limit)
        }, completed: { [weak self] in
            self?.loadGroup(verifying: true)
        }))
    }

    private func configurePosting(channel: TelegramChannel) {
        let joinToSend = self.mode == .members
        if self.mode == .admins || channel.flags.contains(.joinToSend) == joinToSend {
            self.readBio { [weak self] in
                self?.saveBio()
            }
            return
        }
        self.disposable.set((self.context.engine.peers.toggleChannelJoinToSend(peerId: channel.id, enabled: joinToSend)
        |> deliverOnMainQueue).start(error: { [weak self] _ in
            guard let self else {
                return
            }
            self.fail(self.strings.Login_UnknownError)
        }, completed: { [weak self] in
            self?.readBio { [weak self] in
                self?.saveBio()
            }
        }))
    }

    private func saveBio() {
        let about = self.about
        self.disposable.set((self.context.engine.accountData.updateAbout(about: about)
        |> deliverOnMainQueue).start(error: { [weak self] _ in
            guard let self else {
                return
            }
            self.fail(self.strings.Login_UnknownError)
        }, completed: { [weak self] in
            guard let self else {
                return
            }
            if self.creating {
                self.forget()
            }
            self.finish(.done(about: about, message: self.doneMessage))
        }))
    }

    private func fail(_ message: String) {
        var message = message
        if self.creating && ProfileWallSetup.hasPending(context: self.context) {
            message += "\n" + self.strings.WallSetup_Partial
        }
        self.finish(.failed(message: message, about: nil))
    }

    private func finish(_ outcome: Outcome) {
        ProfileWallSetup.running.remove(self.context.account.peerId)
        self.completion(outcome)
    }
}
