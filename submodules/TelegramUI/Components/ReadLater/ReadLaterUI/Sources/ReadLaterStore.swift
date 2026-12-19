import Foundation
import SwiftSignalKit
import TelegramCore
import AccountContext
import ReadLaterModel

/// An account's Read Later, kept on this device only: a JSON file in the account's folder, which goes with the account
/// when it logs out (Soneta for Android keeps it in the account's preferences and clears them then).
public final class ReadLaterStore {
    private static var stores: [String: ReadLaterStore] = [:]

    /// The store of the context's account, made on first use. Main thread only.
    public static func shared(context: AccountContext) -> ReadLaterStore {
        assert(Thread.isMainThread)
        let basePath = context.account.basePath
        if let store = self.stores[basePath] {
            return store
        }
        let store = ReadLaterStore(path: basePath + "/soneta-read-later.json")
        self.stores[basePath] = store
        return store
    }

    private let path: String
    private let writeQueue = Queue(name: "ReadLaterStore")
    private let statePromise: ValuePromise<ReadLaterState>

    /// The current state; changes go through the methods below, which save them.
    public private(set) var state: ReadLaterState {
        didSet {
            if self.state != oldValue {
                self.statePromise.set(self.state)
                self.save()
            }
        }
    }

    public var stateSignal: Signal<ReadLaterState, NoError> {
        return self.statePromise.get()
    }

    private init(path: String) {
        self.path = path
        var state = ReadLaterState()
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let decoded = try? JSONDecoder().decode(ReadLaterState.self, from: data) {
            state = decoded
        }
        self.state = state
        self.statePromise = ValuePromise(state, ignoreRepeated: true)
    }

    private func save() {
        let state = self.state
        let path = self.path
        self.writeQueue.async {
            guard let data = try? JSONEncoder().encode(state) else {
                return
            }
            try? data.write(to: URL(fileURLWithPath: path), options: [.atomic])
        }
    }

    public func contains(_ key: ReadLaterEntry.Key) -> Bool {
        return self.state.contains(key)
    }

    public func store(_ entry: ReadLaterEntry) {
        self.state.store(entry)
    }

    public func remove(_ key: ReadLaterEntry.Key) {
        self.state.remove(key)
    }

    public func setRead(_ key: ReadLaterEntry.Key, _ isRead: Bool) {
        self.state.setRead(key, isRead)
    }

    public func setPosition(_ key: ReadLaterEntry.Key, savedAt: Double, position: Int) {
        self.state.setPosition(key, savedAt: savedAt, position: position)
    }

    public func setFontSize(_ fontSize: Int) {
        self.state = ReadLaterState(entries: self.state.entries, fontSize: fontSize)
    }
}
