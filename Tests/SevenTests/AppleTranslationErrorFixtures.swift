import Translation

// Kept apart from files importing Seven, whose own TranslationError would make the name ambiguous.

/// The error installed-only sessions throw for a missing pack; nil before macOS 26, where those sessions do not exist.
func appleNotInstalledError() -> Error? {
    guard #available(macOS 26, *) else { return nil }
    return TranslationError.notInstalled
}

func appleInternalError() -> Error? {
    guard #available(macOS 15, *) else { return nil }
    return TranslationError.internalError
}
