import Foundation

/// The client is branded Soneta, but language packs come from Telegram's translations platform
/// (`ManagedLocalizationUpdatesOperations`) and name the client "Telegram", in every language including English, whose
/// server pack overrides the bundled `en.lproj/Localizable.strings`. `dictFromLocalization` passes the values of the
/// keys below through `rebrand(_:)` when a pack is read; the stored pack stays as the server sent it, so its diffs still
/// apply.
///
/// Only strings about the client on this device are rebranded (access prompts, passcode lock, cache, app updates, the
/// tour, call labels, the in-app browser). The network, the account and the services stay "Telegram": Premium, Stars,
/// gifts, invites, "contacts on Telegram", login codes Telegram sends. `appKeys` is the same set of keys whose English
/// values were changed in the bundled `en.lproj/Localizable.strings`; a key added to one belongs in the other.
public enum AppNameRebranding {
    public static let appName = "Soneta"

    static let appKeys: Set<String> = [
        "Tour.Title1", "Tour.Text2", "Tour.Text3", "Tour.Text4", "Tour.Text5", "Tour.Text6",
        "Contacts.AccessDeniedError", "Contacts.AccessDeniedHelpLandscape", "Contacts.AccessDeniedHelpPortrait",
        "Conversation.UnsupportedMedia", "ShareFileTip.Text", "Conversation.FileHowToText",
        "PasscodeSettings.EncryptDataHelp", "EnterPasscode.TouchId", "DialogList.PasscodeLockHelp",
        "Watch.AppName", "Watch.Location.Access", "Watch.AuthRequired", "Watch.Microphone.Access",
        "Cache.Indexing", "Widget.AuthRequired", "Widget.GalleryTitle", "Application.Name",
        "Calls.RatingTitle", "Call.StatusIncoming", "Call.StatusOngoing", "Call.PhoneCallInProgressMessage",
        "UserInfo.TelegramCall", "UserInfo.TelegramVideoCall",
        "Chat.Context.Phone.TelegramVoiceCall", "Chat.Context.Phone.TelegramVideoCall",
        "Privacy.Calls.IntegrationHelp",
        "InfoPlist.NSContactsUsageDescription", "InfoPlist.NSLocationWhenInUseUsageDescription",
        "InfoPlist.NSLocationAlwaysAndWhenInUseUsageDescription", "InfoPlist.NSLocationAlwaysUsageDescription",
        "Passport.UpdateRequiredError", "Update.Title", "Update.AppVersion", "Update.UpdateApp",
        "Share.AuthTitle", "Share.AuthDescription", "Passcode.AppLockedAlert", "Permissions.CellularDataText.v0",
        "Contacts.PermissionsText", "Conversation.UnsupportedMediaPlaceholder", "Conversation.UnsupportedMedia.Text",
        "Conversation.UpdateTelegram", "ClearCache.StorageCache", "ClearCache.StorageServiceFiles",
        "ClearCache.ClearCache", "Map.HomeAndWorkInfo", "Media.LimitedAccessText",
        "Attachment.LimitedMediaAccessText", "Attachment.CameraAccessText", "ChatImportActivity.OpenApp",
        "Intents.ErrorLockedText", "Premium.AppIcon", "Premium.AppIconInfo",
        "StorageManagement.DescriptionChatUsage", "StorageManagement.DescriptionAppUsage",
        "PowerSavingScreen.OptionAutoplayEffectsText", "Login.ErrorAppOutdated",
        "Story.UnsupportedText", "Story.UnsupportedAction", "Story.Camera.AccessPlaceholderTitle",
        "Gift.Transfer.UpdateRequired.Text", "Contacts.LimitedAccess.Text",
        "WebBrowser.Telegram", "WebBrowser.ClearCookies.Info", "WebBrowser.OpenLinksInfo",
        "PasscodeSettings.LockTelegram", "Chat.Dictation.ErrorSpeechDenied", "AppUpgrade.Running"
    ]

    /// Every `AccessDenied.*` string asks to allow the app in iOS Settings, where it is listed by its display name.
    static let appKeyPrefixes: [String] = ["AccessDenied."]

    public static func appliesTo(key: String) -> Bool {
        if self.appKeys.contains(key) {
            return true
        }
        for prefix in self.appKeyPrefixes where key.hasPrefix(prefix) {
            return true
        }
        return false
    }

    private static let needles: [String] = ["Telegram", "TELEGRAM", "텔레그램", "تيليجرام", "تليجرام", "تلگرام"]

    /// Applied in order. Inflected forms come first: Soneta ends in a vowel where Telegram ends in a consonant, so
    /// Turkish suffixes take a buffer consonant and Korean particles change. Forms not listed here (Polish
    /// "Telegramie") are left as they are rather than guessed at.
    private static let replacements: [(NSRegularExpression, String)] = {
        // Not inside a word, a username (@Telegram_bot) or a link.
        let notLetterBefore = "(?<![\\p{L}\\p{N}@/_])"
        let notLetterAfter = "(?![\\p{L}\\p{N}])"
        let notHangulAfter = "(?!\\p{Script=Hangul})"
        let notService = "(?!\\s(?:Premium|Stars|Business|Ads?|Passport|Gateway|Gifts?|Wallet|Support|FAQ)(?![\\p{L}\\p{N}]))"
        let rules: [(String, String)] = [
            // Korean particles after the name, in Latin or in Hangul.
            ("\(notLetterBefore)(?:Telegram|텔레그램)으로", "소네타로"),
            ("\(notLetterBefore)(?:Telegram|텔레그램)이\(notHangulAfter)", "소네타가"),
            ("\(notLetterBefore)(?:Telegram|텔레그램)을\(notHangulAfter)", "소네타를"),
            ("\(notLetterBefore)(?:Telegram|텔레그램)은\(notHangulAfter)", "소네타는"),
            ("\(notLetterBefore)(?:Telegram|텔레그램)과\(notHangulAfter)", "소네타와"),
            ("텔레그램", "소네타"),
            // Turkish case suffixes after an apostrophe.
            ("\(notLetterBefore)Telegram['’](?:ın|in)\(notLetterAfter)", "Soneta'nın"),
            ("\(notLetterBefore)Telegram['’](?:ı|i)\(notLetterAfter)", "Soneta'yı"),
            ("\(notLetterBefore)Telegram['’](?:a|e)\(notLetterAfter)", "Soneta'ya"),
            ("\(notLetterBefore)Telegram['’](?:la|le)\(notLetterAfter)", "Soneta'yla"),
            // The bare name. A Hangul particle may follow it directly ("Telegram에서").
            // A service keeps its name ("Telegram Premium"), as in the bundled English strings.
            ("\(notLetterBefore)Telegram(?![\\p{L}\\p{N}_&&[^\\p{Script=Hangul}]])\(notService)", "Soneta"),
            ("\(notLetterBefore)TELEGRAM\(notLetterAfter)", "SONETA"),
            // Arabic and Persian spell the name out; a prefix attached to it stays attached.
            ("تيليجرام|تليجرام", "سونيتا"),
            ("تلگرام", "سونتا")
        ]
        return rules.map { pattern, template in
            return (try! NSRegularExpression(pattern: pattern, options: []), NSRegularExpression.escapedTemplate(for: template))
        }
    }()

    public static func rebrand(_ value: String) -> String {
        if !self.needles.contains(where: { value.contains($0) }) {
            return value
        }
        var result = value
        for (regex, template) in self.replacements {
            result = regex.stringByReplacingMatches(in: result, options: [], range: NSRange(result.startIndex..., in: result), withTemplate: template)
        }
        return result
    }
}
