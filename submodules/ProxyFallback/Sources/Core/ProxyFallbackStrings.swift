import Foundation

/// The proxy fallback's strings, in English and Russian (as Soneta for Android has them).
///
/// Telegram's language packs, which `PresentationStrings` reads, have no such keys, and a key missing from the user's pack
/// falls back to the bundled English, so they are kept here: a Russian pack (`PresentationStrings.baseLanguageCode`
/// "ru") reads them in Russian, any other in English. The fallback matters most where Telegram is blocked, and Russian is
/// the language of most of those users.
public struct ProxyFallbackStrings: Equatable {
    public let isRussian: Bool

    public init(languageCode: String) {
        self.isRussian = languageCode.lowercased().hasPrefix("ru")
    }

    /// The switch in Settings ▸ Proxy.
    public var connectAutomatically: String {
        return self.isRussian ? "Подключаться автоматически" : "Connect automatically"
    }

    /// The text under the switch.
    public var connectAutomaticallyInfo: String {
        return self.isRussian
            ? "Если Telegram недоступен напрямую, Soneta подключится через бесплатный публичный прокси и сама сменит его, когда он перестанет работать. Сообщения остаются зашифрованными: владелец прокси видит только ваш IP-адрес и то, что вы пользуетесь Telegram."
            : "If Telegram cannot be reached directly, Soneta connects through a free public proxy and moves to another one when it stops working. Your messages stay encrypted; the proxy owner sees only your IP address and that you use Telegram."
    }

    /// The mark on the proxy the fallback picked, in the proxy list.
    public var automaticLabel: String {
        return self.isRussian ? "авто" : "auto"
    }

    /// The toast shown once the fallback has connected.
    public var connected: String {
        return self.isRussian
            ? "Telegram недоступен напрямую — Soneta подключилась через публичный прокси."
            : "Telegram is unreachable directly, so Soneta connected through a public proxy."
    }
}
