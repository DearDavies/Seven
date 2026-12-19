import Foundation

/// Persist stable action identifiers. The settings page and the native menu use the same groups.
enum StatusCommand: String, CaseIterable {
    case selection, translateScreenshot, translateImage, input, replace, history
    case capture, fullScreen, previousArea, scroll, record, pin, togglePins, closePin, closeAllPins, file, clipboard, shelf
    case ocr, silentOCR, clipboardOCR, fileOCR, ocrWindow

    static let groups: [(title: String, commands: [StatusCommand])] = [
        ("translationGroup", [.selection, .translateScreenshot, .translateImage, .input, .replace, .history]),
        ("settings.group.captureAndRecording", [.capture, .fullScreen, .previousArea, .scroll, .record, .pin, .togglePins, .closePin, .closeAllPins, .file, .clipboard, .shelf]),
        ("menu.ocr", [.ocr, .silentOCR, .clipboardOCR, .fileOCR, .ocrWindow])
    ]

    var title: String {
        let key: String = switch self {
        case .selection: "translateSelection"
        case .translateScreenshot: "translateScreenshot"
        case .translateImage: "imageTranslation.action"
        case .input: "translateTypedText"
        case .replace: "translateAndReplace"
        case .history: "history.title"
        case .capture: "screenshot"
        case .fullScreen: "captureFullScreen"
        case .previousArea: "capture.previousArea"
        case .scroll: "scrollingScreenshot"
        case .record: "screenRecording.region"
        case .pin: "pinFromClipboard"
        case .togglePins: "showOrHideAllPins"
        case .closePin: "closePin"
        case .closeAllPins: "closeAllPins"
        case .file: "openLocalImage"
        case .clipboard: "openClipboardImage"
        case .shelf: "screenshotShelf.title"
        case .ocr: "menu.screenOCR"
        case .silentOCR: "silentOCR"
        case .clipboardOCR: "clipboardOCR"
        case .fileOCR: "localImageOCR"
        case .ocrWindow: "openOCRWindow"
        }
        return L10n.text(key)
    }
}

struct StatusMenuPreferences: RawRepresentable, Equatable {
    static let key = "statusMenu.commands.v1"
    /// Every command starts visible; people hide the ones they do not need from each settings pane.
    static let recommended = StatusMenuPreferences(commands: Set(StatusCommand.allCases))
    private var commands: Set<StatusCommand>
    private init(commands: Set<StatusCommand>) { self.commands = commands }

    init(rawValue: String) {
        commands = Set(rawValue.split(separator: ",").compactMap { StatusCommand(rawValue: String($0)) })
    }

    var rawValue: String { commands.map(\.rawValue).sorted().joined(separator: ",") }

    subscript(command: StatusCommand) -> Bool {
        get { commands.contains(command) }
        set {
            if newValue { commands.insert(command) }
            else { commands.remove(command) }
        }
    }

    func includes(_ command: StatusCommand, shelfEnabled: Bool) -> Bool {
        self[command] && (command != .shelf || shelfEnabled)
    }

    static func installIfNeeded(in defaults: UserDefaults) {
        guard defaults.object(forKey: key) == nil else { return }
        defaults.set(recommended.rawValue, forKey: key)
    }
}
