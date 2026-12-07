import Foundation
import SwiftUI

/// The language the app shows, chosen inside the app. Traditional Chinese unless the user picks
/// another, whatever the system language is.
///
/// Strings live in Localizable.xcstrings under stable keys. Each lookup goes to the chosen
/// language's .lproj bundle, so switching takes effect at once without restarting the app.
enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case traditionalChinese = "zh-Hant"
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    static let storageKey = "appLanguage"
    static let standard = AppLanguage.traditionalChinese

    /// The saved choice. Safe to read from any thread, for text made outside SwiftUI views.
    static var current: AppLanguage {
        UserDefaults.standard.string(forKey: storageKey).flatMap(AppLanguage.init(rawValue:)) ?? standard
    }

    var id: String { rawValue }
    var locale: Locale { Locale(identifier: rawValue) }

    /// The language's name in itself, as language menus show it.
    var nativeName: String {
        switch self {
        case .traditionalChinese: "繁體中文"
        case .simplifiedChinese: "简体中文"
        case .english: "English"
        }
    }

    /// Looks up `key` in this language and fills in any `%@` / `%ld` arguments.
    func callAsFunction(_ key: String, _ arguments: any CVarArg...) -> String {
        let bundle = Bundle.main.path(forResource: rawValue, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
        let format = bundle.localizedString(forKey: key, value: nil, table: nil)
        return arguments.isEmpty ? format : String(format: format, locale: locale, arguments: arguments)
    }
}

extension EnvironmentValues {
    @Entry var language = AppLanguage.standard
}
