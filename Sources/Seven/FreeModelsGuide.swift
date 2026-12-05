import Foundation

enum FreeModelsGuide {
    private static let page = URL(string: "https://crismakes.github.io/Seven/free-models/")!

    static func url(for language: InterfaceLanguage) -> URL {
        let code = language == .system ? InterfaceLanguage.english.rawValue : language.rawValue
        return page.appending(queryItems: [URLQueryItem(name: "lang", value: code)])
    }
}
