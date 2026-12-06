import XCTest
import TelegramCore
@testable import TelegramPresentationData

final class AppNameRebrandingTests: XCTestCase {
    private func dict(_ entries: [LocalizationEntry]) -> [String: String] {
        return dictFromLocalization(Localization(version: 1, entries: entries))
    }

    func testServerPackRebrandsStringsAboutTheClient() {
        let result = self.dict([
            .string(key: "AccessDenied.Camera", value: "Telegram needs access to your camera.\n\nPlease go to Settings > Privacy > Camera and set Telegram to ON."),
            .string(key: "Update.Title", value: "Telegram Update"),
            .string(key: "Conversation.UpdateTelegram", value: "UPDATE TELEGRAM")
        ])
        XCTAssertEqual(result["AccessDenied.Camera"], "Soneta needs access to your camera.\n\nPlease go to Settings > Privacy > Camera and set Soneta to ON.")
        XCTAssertEqual(result["Update.Title"], "Soneta Update")
        XCTAssertEqual(result["Conversation.UpdateTelegram"], "UPDATE SONETA")
    }

    func testServerPackKeepsTelegramForTheNetworkAndServices() {
        let result = self.dict([
            .string(key: "Notification.Joined", value: "%@ joined Telegram"),
            .string(key: "Premium.Terms", value: "By purchasing a Premium subscription, you agree to the Telegram [Terms of Service](terms)."),
            .pluralizedString(key: "Contacts.ImportersCount", zero: nil, one: "1 contact on Telegram", two: nil, few: nil, many: nil, other: "%@ contacts on Telegram")
        ])
        XCTAssertEqual(result["Notification.Joined"], "%@ joined Telegram")
        XCTAssertEqual(result["Premium.Terms"], "By purchasing a Premium subscription, you agree to the Telegram [Terms of Service](terms).")
        XCTAssertEqual(result["Contacts.ImportersCount_1"], "1 contact on Telegram")
        XCTAssertEqual(result["Contacts.ImportersCount_any"], "%@ contacts on Telegram")
    }

    func testInflectedAndTransliteratedForms() {
        XCTAssertEqual(AppNameRebranding.rebrand("Telegram'ın erişmesi gerekiyor"), "Soneta'nın erişmesi gerekiyor")
        XCTAssertEqual(AppNameRebranding.rebrand("Telegram'a izin verin"), "Soneta'ya izin verin")
        XCTAssertEqual(AppNameRebranding.rebrand("텔레그램이 카메라에 접근"), "소네타가 카메라에 접근")
        XCTAssertEqual(AppNameRebranding.rebrand("Telegram에서 읽기"), "Soneta에서 읽기")
        XCTAssertEqual(AppNameRebranding.rebrand("يحتاج تيليجرام إلى"), "يحتاج سونيتا إلى")
        XCTAssertEqual(AppNameRebranding.rebrand("تلگرام نیاز دارد"), "سونتا نیاز دارد")
    }

    func testNamesAndServicesInsideRebrandedStringsAreKept() {
        XCTAssertEqual(AppNameRebranding.rebrand("Ask @Telegram_bot or open https://t.me/Telegram"), "Ask @Telegram_bot or open https://t.me/Telegram")
        XCTAssertEqual(AppNameRebranding.rebrand("Lock Telegram, keep Telegram Premium"), "Lock Soneta, keep Telegram Premium")
        XCTAssertEqual(AppNameRebranding.rebrand("Przeczytaj w Telegramie"), "Przeczytaj w Telegramie")
    }
}
