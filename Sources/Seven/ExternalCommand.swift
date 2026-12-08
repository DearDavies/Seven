import Foundation

enum ExternalCommand: Equatable {
    case translate(text: String?, from: String?, to: String?)
    case translateSelection
    case translateScreenshot
    case ocr
    case screenshot
    case longScreenshot
    case pinClipboard
    case settings
}

struct ExternalCommandURLParser {
    static let maximumTextBytes = 20_000
    // A percent-encoded byte can occupy three ASCII characters on the wire.
    private static let maximumURLBytes = maximumTextBytes * 3 + 512

    let scheme: String

    func parse(_ url: URL) -> ExternalCommand? {
        let encoded = url.absoluteString
        guard url.scheme?.lowercased() == scheme.lowercased(),
              encoded.utf8.count <= Self.maximumURLBytes,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let action = components.percentEncodedHost?.lowercased(),
              components.fragment == nil,
              encoded.prefix(while: { $0 != "?" }).lowercased() == "\(scheme.lowercased())://\(action)" else { return nil }

        if action == "translate" { return parseTranslation(components.queryItems ?? []) }
        guard components.percentEncodedQuery == nil else { return nil }
        switch action {
        case "translate-selection": return .translateSelection
        case "translate-screenshot": return .translateScreenshot
        case "ocr": return .ocr
        case "screenshot": return .screenshot
        case "long-screenshot": return .longScreenshot
        case "pin-clipboard": return .pinClipboard
        case "settings": return .settings
        default: return nil
        }
    }

    private func parseTranslation(_ items: [URLQueryItem]) -> ExternalCommand? {
        var parameters: [String: String] = [:]
        for item in items {
            guard ["text", "from", "to"].contains(item.name),
                  parameters[item.name] == nil,
                  let value = item.value else { return nil }
            parameters[item.name] = value
        }
        let text = parameters["text"]
        if let text {
            guard text.utf8.count <= Self.maximumTextBytes,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !text.unicodeScalars.contains(where: { scalar in
                      (scalar.value < 32 && ![9, 10, 13].contains(scalar.value)) || scalar.value == 127
                  }) else { return nil }
        }
        for key in ["from", "to"] {
            if let code = parameters[key], code != LanguageCatalog.automatic,
               LanguageCatalog.language(code) == nil { return nil }
        }
        return .translate(text: text, from: parameters["from"], to: parameters["to"])
    }
}
