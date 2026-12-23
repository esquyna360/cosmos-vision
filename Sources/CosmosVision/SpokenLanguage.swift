import Foundation

enum SpokenLanguage: String, CaseIterable {
    case portuguese = "pt"
    case english = "en"
    case spanish = "es"

    static let choices = ["auto"] + allCases.map(\.rawValue)

    static var ofTheMac: SpokenLanguage {
        Locale.preferredLanguages.lazy.compactMap { SpokenLanguage(rawValue: String($0.prefix(2)).lowercased()) }.first ?? .english
    }

    static var current: SpokenLanguage { SpokenLanguage(rawValue: Settings.language) ?? ofTheMac }

    private var defaultRegion: String {
        switch self {
        case .portuguese: return "pt-BR"
        case .english: return "en-US"
        case .spanish: return "es-ES"
        }
    }

    var speechLocales: [Locale] {
        let regional = Locale.preferredLanguages.filter { $0.lowercased().hasPrefix(rawValue) }
        return (regional + [defaultRegion]).map(Locale.init(identifier:))
    }
}

func localized(_ portuguese: String, _ english: String, _ spanish: String) -> String {
    switch SpokenLanguage.current {
    case .portuguese: return portuguese
    case .english: return english
    case .spanish: return spanish
    }
}
