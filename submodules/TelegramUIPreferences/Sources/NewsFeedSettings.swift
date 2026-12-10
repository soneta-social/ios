import Foundation
import TelegramCore
import SwiftSignalKit

/// How the News tab draws a post row.
public enum NewsFeedDisplayMode: Int32, Codable, Equatable {
    /// The channel line, up to three lines of text and a thumbnail on the right.
    case compact = 0
    /// A full post, as a feed in Threads or X: the message bubble's content, its media in a horizontal
    /// gallery under the text.
    case expanded = 1
    /// Posts as a channel's chat shows them: bubbles with tails on the chat's wallpaper, media inside, time and views
    /// in the bubble's status line, reactions and comments, the channel's avatar beside a run's last bubble. A build
    /// that does not know it reads it as `.compact`.
    case bubbles = 2
}

public struct NewsFeedSettings: Codable, Equatable {
    public var displayMode: NewsFeedDisplayMode

    /// Bubbles until the user picks a mode (2026-12-09; Compact before). A stored choice is kept.
    public static var defaultSettings: NewsFeedSettings {
        return NewsFeedSettings(displayMode: .bubbles)
    }

    public init(displayMode: NewsFeedDisplayMode) {
        self.displayMode = displayMode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        if let rawValue = try container.decodeIfPresent(Int32.self, forKey: "displayMode") {
            // A mode this build does not know (a later build's) reads as Compact. The old Expanded is no longer offered
            // (2026-12-09): the menu's Expanded is Bubbles, so a stored Expanded reads as Bubbles.
            let displayMode = NewsFeedDisplayMode(rawValue: rawValue) ?? .compact
            self.displayMode = displayMode == .expanded ? .bubbles : displayMode
        } else {
            self.displayMode = NewsFeedSettings.defaultSettings.displayMode
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode(self.displayMode.rawValue, forKey: "displayMode")
    }

    public func withUpdatedDisplayMode(_ displayMode: NewsFeedDisplayMode) -> NewsFeedSettings {
        return NewsFeedSettings(displayMode: displayMode)
    }
}

public func updateNewsFeedSettingsInteractively(accountManager: AccountManager<TelegramAccountManagerTypes>, _ f: @escaping (NewsFeedSettings) -> NewsFeedSettings) -> Signal<Void, NoError> {
    return accountManager.transaction { transaction -> Void in
        transaction.updateSharedData(ApplicationSpecificSharedDataKeys.newsFeedSettings, { entry in
            let currentSettings: NewsFeedSettings
            if let entry = entry?.get(NewsFeedSettings.self) {
                currentSettings = entry
            } else {
                currentSettings = NewsFeedSettings.defaultSettings
            }
            return SharedPreferencesEntry(f(currentSettings))
        })
    }
}
