import Foundation

/// Soneta's own places on Telegram. They are constants, not localized strings: the cloud language packs override every
/// string key they know, and `Settings.TipsUsername` there names Telegram's tips channel (TelegramTips and its localized
/// copies).
public enum SonetaLinks {
    /// Settings ▸ Telegram Features opens Soneta's channel, t.me/thesoneta.
    public static let featuresChannelUsername = "thesoneta"
}
