import AppKit
import ApplicationServices
import Carbon
import Foundation

enum SelectionReadError: LocalizableIssue, Equatable {
    case accessibilityPermission
    case noSelection
    case copyTimedOut

    var issue: LocalizedMessage {
        switch self {
        case .accessibilityPermission:
            return .key("sevenNeedsAccessibilityPermissionToReadSelected")
        case .noSelection:
            return .key("couldNotGetTheSelectedTextMake")
        case .copyTimedOut:
            return .key("theOtherAppDidNotProvideIts")
        }
    }

    /// Fixed technical name for the diagnostic log, independent of the interface language.
    var diagnosticReason: String {
        switch self {
        case .accessibilityPermission: return "accessibilityPermission"
        case .noSelection: return "noSelection"
        case .copyTimedOut: return "copyTimedOut"
        }
    }
}

struct SelectedText: Equatable, Sendable {
    /// How the text was obtained. Logged so that a broken copy fallback shows up in diagnostics.
    enum Route: String, Sendable {
        case accessibility
        case copy
    }

    let text: String
    let appKitBounds: CGRect?
    let route: Route

    init(
        text: String,
        appKitBounds: CGRect?,
        route: Route = .accessibility
    ) {
        self.text = text
        self.appKitBounds = appKitBounds
        self.route = route
    }
}

enum SelectionTextDecoder {
    private static let fileTypes: Set<NSPasteboard.PasteboardType> = [
        .fileURL,
        .init("NSFilenamesPboardType"), .init("NSFileContentsPboardType"), .init("NSFilesPromisePboardType"),
        .init("com.apple.pasteboard.promised-file-url"), .init("com.apple.pasteboard.promised-file-content-type")
    ]

    static func containsFilePayload(_ pasteboard: NSPasteboard) -> Bool {
        if let types = pasteboard.types, !fileTypes.isDisjoint(with: types) { return true }
        return pasteboard.string(forType: .URL).flatMap(URL.init(string:))?.isFileURL == true
    }

    enum EditorCopyMetadataResult: Equatable {
        case notPresent
        case realSelection
        case emptySelection
        case unverifiable
    }

    enum ChromiumCustomDataLookup: Equatable {
        case found(String)
        case notFound
        case unverifiable
    }

    static let maximumChromiumCustomDataBytes = 256 * 1024
    static let maximumChromiumCustomDataPairs: UInt32 = 64

    /// Inspects Monaco / VS Code clipboard metadata to distinguish real selections, empty-selection line copies, and unverifiable payloads.
    static func editorCopyMetadata(in pasteboard: NSPasteboard) -> EditorCopyMetadataResult {
        let chromiumCustomData = NSPasteboard.PasteboardType("org.chromium.web-custom-data")
        let vscodeEditorData = NSPasteboard.PasteboardType("vscode-editor-data")
        var sawUnverifiable = false
        var sawRealSelection = false
        for item in pasteboard.pasteboardItems ?? [] {
            if item.types.contains(vscodeEditorData) {
                guard let data = item.data(forType: vscodeEditorData),
                      let isEmpty = parseEmptySelectionFlag(fromJSON: data) else {
                    sawUnverifiable = true
                    continue
                }
                if isEmpty { return .emptySelection }
                sawRealSelection = true
            }
            if item.types.contains(chromiumCustomData) {
                guard let data = item.data(forType: chromiumCustomData) else {
                    sawUnverifiable = true
                    continue
                }
                switch chromiumCustomDataEntry(forKey: "vscode-editor-data", in: data) {
                case .found(let jsonString):
                    guard let jsonData = jsonString.data(using: .utf8),
                          let isEmpty = parseEmptySelectionFlag(fromJSON: jsonData) else {
                        sawUnverifiable = true
                        continue
                    }
                    if isEmpty { return .emptySelection }
                    sawRealSelection = true
                case .notFound:
                    break
                case .unverifiable:
                    sawUnverifiable = true
                }
            }
        }
        if sawUnverifiable { return .unverifiable }
        return sawRealSelection ? .realSelection : .notPresent
    }

    static func shouldRejectEditorCopy(_ pasteboard: NSPasteboard, rejectUnverifiable: Bool) -> Bool {
        switch editorCopyMetadata(in: pasteboard) {
        case .emptySelection:
            return true
        case .unverifiable:
            return rejectUnverifiable
        case .notPresent, .realSelection:
            return false
        }
    }

    private static func parseEmptySelectionFlag(fromJSON data: Data) -> Bool? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["isFromEmptySelection"] else { return nil }
        let ref = raw as AnyObject
        guard CFGetTypeID(ref) == CFBooleanGetTypeID(), let flag = raw as? Bool else { return nil }
        return flag
    }

    /// Parses Chromium's `Pickle` layout for `org.chromium.web-custom-data`: uint32 payloadSize, uint32 pairCount, then 4-byte aligned UTF-16LE (key, value) pairs.
    static func chromiumCustomDataEntry(forKey targetKey: String, in data: Data) -> ChromiumCustomDataLookup {
        guard data.count >= 8, data.count <= maximumChromiumCustomDataBytes else { return .unverifiable }
        func readUInt32(at offset: Int, limit: Int) -> UInt32? {
            guard offset >= 0, limit <= data.count, limit - offset >= 4 else { return nil }
            let base = data.startIndex + offset
            return UInt32(data[base])
                | (UInt32(data[base + 1]) << 8)
                | (UInt32(data[base + 2]) << 16)
                | (UInt32(data[base + 3]) << 24)
        }
        func readUTF16String(offset: inout Int, limit: Int) -> String? {
            guard let charCount = readUInt32(at: offset, limit: limit) else { return nil }
            offset += 4
            let remainingBytes = limit - offset
            guard remainingBytes >= 0, Int(charCount) <= remainingBytes / 2 else { return nil }
            let byteCount = Int(charCount) * 2
            let padded = (byteCount + 3) & ~3
            guard padded <= remainingBytes else { return nil }
            let slice = data[(data.startIndex + offset)..<(data.startIndex + offset + byteCount)]
            offset += padded
            return String(data: slice, encoding: .utf16LittleEndian)
        }

        guard let payloadSize = readUInt32(at: 0, limit: data.count),
              payloadSize >= 4,
              Int(payloadSize) <= data.count - 4 else { return .unverifiable }
        let limit = 4 + Int(payloadSize)
        guard let pairCount = readUInt32(at: 4, limit: limit),
              pairCount <= maximumChromiumCustomDataPairs else { return .unverifiable }
        var offset = 8
        var matchedValue: String?
        for _ in 0..<pairCount {
            guard offset < limit,
                  let key = readUTF16String(offset: &offset, limit: limit),
                  let value = readUTF16String(offset: &offset, limit: limit),
                  offset <= limit else { return .unverifiable }
            if key == targetKey, matchedValue == nil {
                matchedValue = value
            }
        }
        return matchedValue.map(ChromiumCustomDataLookup.found) ?? .notFound
    }

    static func normalized(_ value: String) -> String? {
        let normalized = value
            .replacingOccurrences(of: "\0", with: "")
            .precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, !normalized.contains("\u{FFFD}") else { return nil }
        return normalized
    }

    static func substring(_ value: String, utf16Range: CFRange) -> String? {
        guard utf16Range.location >= 0, utf16Range.length > 0 else { return nil }
        let range = NSRange(location: utf16Range.location, length: utf16Range.length)
        let source = value as NSString
        guard NSMaxRange(range) <= source.length else { return nil }
        guard !CFStringIsSurrogateLowCharacter(source.character(at: range.location)),
              !CFStringIsSurrogateHighCharacter(source.character(at: NSMaxRange(range) - 1)) else { return nil }
        return normalized(source.substring(with: range))
    }

    static func text(from pasteboard: NSPasteboard) -> String? {
        let values = (pasteboard.pasteboardItems ?? []).compactMap(text(from:))
        if !values.isEmpty { return normalized(values.joined(separator: "\n")) }
        return normalized(pasteboard.string(forType: .string) ?? "")
    }

    private static func text(from item: NSPasteboardItem) -> String? {
        if let value = item.string(forType: .string), let normalized = normalized(value) {
            return normalized
        }
        if let data = item.data(forType: .rtf),
           let attributed = NSAttributedString(rtf: data, documentAttributes: nil),
           let normalized = normalized(attributed.string) {
            return normalized
        }
        if let data = item.data(forType: .html),
           let attributed = try? NSAttributedString(
               data: data,
               options: [
                   .documentType: NSAttributedString.DocumentType.html,
                   .characterEncoding: String.Encoding.utf8.rawValue
               ],
               documentAttributes: nil
           ),
           let normalized = normalized(attributed.string) {
            return normalized
        }
        return nil
    }
}

enum AccessibilityCoordinateSpace {
    static func appKitRect(fromAccessibility rect: CGRect, primaryScreenMaxY: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: primaryScreenMaxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}

struct PasteboardSnapshot {
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let autoGeneratedType = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let defaultBubbleSnapshotByteLimit = 16 * 1024 * 1024

    struct Item {
        let values: [(NSPasteboard.PasteboardType, Data)]
    }

    let items: [Item]

    static func capture(from pasteboard: NSPasteboard) -> PasteboardSnapshot {
        let items = (pasteboard.pasteboardItems ?? []).map { item in
            Item(values: item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            })
        }
        return PasteboardSnapshot(items: items)
    }

    private static let legacyAliasCanonicalTypes: [NSPasteboard.PasteboardType: NSPasteboard.PasteboardType] = [
        NSPasteboard.PasteboardType("NSStringPboardType"): .string,
        NSPasteboard.PasteboardType("NSRTFPboardType"): .rtf,
        NSPasteboard.PasteboardType("NSRTFDPboardType"): .rtfd,
        NSPasteboard.PasteboardType("NSHTMLPboardType"): .html,
        NSPasteboard.PasteboardType("NSTIFFPboardType"): .tiff,
        NSPasteboard.PasteboardType("NSPDFPboardType"): .pdf,
        NSPasteboard.PasteboardType("NSURLPboardType"): .URL,
        NSPasteboard.PasteboardType("NSFilenamesPboardType"): .fileURL
    ]

    /// Strict lossless capture for automated fallback: reads types lazily and aborts immediately if any type cannot be read, any non-equivalent type cannot be written back, or total bytes exceed `maxBytes`.
    static func capture(from pasteboard: NSPasteboard, maxBytes: Int) -> PasteboardSnapshot? {
        guard let sourceItems = pasteboard.pasteboardItems, !sourceItems.isEmpty else {
            return PasteboardSnapshot(items: [])
        }
        let lazyItems = sourceItems.map { item in
            item.types.map { type in (type, { item.data(forType: type) }) }
        }
        return capture(lazyItems: lazyItems, maxBytes: maxBytes)
    }

    static func capture(lazyItems: [[(NSPasteboard.PasteboardType, () -> Data?)]], maxBytes: Int) -> PasteboardSnapshot? {
        var totalBytes = 0
        var items: [Item] = []
        for lazyEntries in lazyItems {
            let probeItem = NSPasteboardItem()
            var values: [(NSPasteboard.PasteboardType, Data)] = []
            var writableByType: [NSPasteboard.PasteboardType: Data] = [:]
            var unwritable: [(NSPasteboard.PasteboardType, Data)] = []
            var hadNonTransientType = false
            for (type, readData) in lazyEntries {
                if type == transientType || type == autoGeneratedType { continue }
                hadNonTransientType = true
                guard let data = readData() else { return nil }
                if probeItem.setData(data, forType: type) {
                    if totalBytes + data.count > maxBytes { return nil }
                    totalBytes += data.count
                    values.append((type, data))
                    writableByType[type] = data
                } else {
                    guard legacyAliasCanonicalTypes[type] != nil, data.count <= maxBytes else { return nil }
                    unwritable.append((type, data))
                }
            }
            // Only skip an unwritable legacy alias when its canonical UTI is also present, writable, and byte-for-byte identical.
            for (type, data) in unwritable {
                guard let canonical = legacyAliasCanonicalTypes[type],
                      writableByType[canonical] == data else {
                    return nil
                }
            }
            if hadNonTransientType && values.isEmpty { return nil }
            if !values.isEmpty { items.append(Item(values: values)) }
        }
        return PasteboardSnapshot(items: items)
    }

    @discardableResult
    func restore(
        to pasteboard: NSPasteboard,
        ifUnchangedSince expectedChangeCount: Int,
        markTransient: Bool = false,
        requireAllTypes: Bool = false
    ) -> Bool {
        var restored: [NSPasteboardItem] = []
        for snapshot in items {
            guard !snapshot.values.isEmpty else { continue }
            let item = NSPasteboardItem()
            var wroteValue = false
            for (type, data) in snapshot.values {
                if item.setData(data, forType: type) {
                    wroteValue = true
                } else if requireAllTypes {
                    return false
                }
            }
            guard wroteValue else { return false }
            restored.append(item)
        }
        if !items.isEmpty && restored.isEmpty { return false }
        if markTransient, let first = restored.first {
            _ = first.setData(Data(), forType: Self.transientType)
            _ = first.setData(Data(), forType: Self.autoGeneratedType)
        }
        guard pasteboard.changeCount == expectedChangeCount else { return false }
        pasteboard.clearForOwnWrite()
        guard !restored.isEmpty else { return true }
        return pasteboard.writeObjects(restored)
    }

    static func containsSensitiveOrTransientPayload(_ pasteboard: NSPasteboard) -> Bool {
        guard let types = pasteboard.types else { return false }
        let blocked: Set<NSPasteboard.PasteboardType> = [transientType, autoGeneratedType, concealedType]
        return !blocked.isDisjoint(with: types)
    }
}

final class SelectionReader: @unchecked Sendable {
    enum CopyMode {
        case confirmedSelection
        case unknownSelection
    }

    enum CopyMenuState {
        case enabled
        case disabled
        case unknown
    }

    enum CopyMenuProbe: @unchecked Sendable {
        case enabled(AXUIElement)
        case disabled
        case unavailable

        var availability: CopyMenuState {
            switch self {
            case .enabled: return .enabled
            case .disabled: return .disabled
            case .unavailable: return .unknown
            }
        }

        var item: AXUIElement? {
            if case .enabled(let item) = self { return item }
            return nil
        }
    }

    enum CopyCommandPlan: Equatable, Sendable {
        case skip
        case menuPress
        case menuPressThenKey
        case keyOnly
    }

    struct BubbleCopyCommand: @unchecked Sendable {
        let plan: CopyCommandPlan
        let menuItem: AXUIElement?
    }

    enum BubbleAccessibilityResult: Equatable, Sendable {
        case text(SelectedText)
        case none
        case blocked
        case unavailable
    }

    private enum AccessibilitySelection {
        case none
        case unreadableText
        case unknown
        case text(SelectedText)
    }

    private static let bubbleMessagingTimeout: Float = 0.06
    private static let protectedContentAttribute = "AXContainsProtectedContent"
    private static let bubbleAncestryAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute, protectedContentAttribute
    ] as CFArray
    private static let copyMenuShortcutAttributes = [
        kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXEnabledAttribute
    ] as CFArray
    private static let textInputRoles = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
    private static let textSelectionRoles = textInputRoles + [kAXStaticTextRole, "AXWebArea"]
    private static let objectSelectionRoles: Set<String> = [
        "AXIcon", kAXImageRole, kAXRowRole, kAXOutlineRole, kAXBrowserRole, kAXListRole, kAXTableRole,
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXMenuRole, kAXMenuItemRole
    ]

    @MainActor private var isCopyBusy = false
    private let usesCustomAttributeReader: Bool

    init(
        parameterizedAttribute: @escaping (AXUIElement, String, CFTypeRef) -> CFTypeRef? = SelectionReader.systemParameterizedAttribute,
        attribute: ((AXUIElement, String) -> CFTypeRef?)? = nil
    ) {
        self.usesCustomAttributeReader = attribute != nil
        self.readAttribute = attribute ?? SelectionReader.systemAttribute
        self.readParameterizedAttribute = parameterizedAttribute
    }

    private let readAttribute: (AXUIElement, String) -> CFTypeRef?
    private let readParameterizedAttribute: (AXUIElement, String, CFTypeRef) -> CFTypeRef?
    private let selectedTextMarkerRangeAttribute = "AXSelectedTextMarkerRange"
    private let stringForTextMarkerRangeAttribute = "AXStringForTextMarkerRange"
    private let lengthForTextMarkerRangeAttribute = "AXLengthForTextMarkerRange"
    private let boundsForTextMarkerRangeAttribute = "AXBoundsForTextMarkerRange"

    static var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }

    func readSelection(applicationPID: pid_t? = nil) async throws -> SelectedText {
        guard AXIsProcessTrusted() else {
            throw SelectionReadError.accessibilityPermission
        }
        guard let targetPID = applicationPID ?? NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            throw SelectionReadError.noSelection
        }
        let bundleID = NSRunningApplication(processIdentifier: targetPID)?.bundleIdentifier
        let isMonacoHost = SelectionBubblePolicy.hasUnreliableCaretTextArea(bundleID: bundleID)
        return try await readSelection(
            focused: focusedElement(applicationPID: targetPID),
            applicationPID: targetPID,
            treatsEmptyTextAreaAsUnavailable: isMonacoHost,
            copyMenuState: { self.copyMenuState(application: AXUIElementCreateApplication(targetPID)) },
            copyFallback: { mode in
                try await self.readUsingCopyFallback(
                    applicationPID: targetPID,
                    mode: mode,
                    rejectUnverifiableEditorMetadata: isMonacoHost
                )
            }
        )
    }

    func readSelection(
        focused: AXUIElement?, applicationPID: pid_t?,
        treatsEmptyTextAreaAsUnavailable: Bool = false,
        copyMenuState: () -> CopyMenuState = { .unknown },
        copyFallback: (CopyMode) async throws -> String
    ) async throws -> SelectedText {
        if let focused, let applicationPID {
            var owner: pid_t = 0
            guard AXUIElementGetPid(focused, &owner) == .success, owner == applicationPID else {
                throw SelectionReadError.noSelection
            }
        }

        let mode: CopyMode
        switch focused.map({ accessibilitySelection(startingAt: $0, treatsEmptyTextAreaAsUnavailable: treatsEmptyTextAreaAsUnavailable) }) ?? .unknown {
        case .none:
            throw SelectionReadError.noSelection
        case .unreadableText:
            mode = .confirmedSelection
        case .unknown:
            mode = .unknownSelection
        case .text(let selection):
            return selection
        }
        try Task.checkCancellation()
        if mode == .unknownSelection, case .disabled = copyMenuState() { throw SelectionReadError.noSelection }
        return SelectedText(text: try await copyFallback(mode), appKitBounds: nil, route: .copy)
    }

    private func hasReportedTextRange(in element: AXUIElement, primary: CFRange?) -> Bool {
        if let primary, primary.length > 0 { return true }
        let ranges = attribute(kAXSelectedTextRangesAttribute, from: element) as? [AnyObject]
        return ranges?.contains { (textRange(from: $0)?.length ?? 0) > 0 } == true
    }

    private func textRange(from value: CFTypeRef) -> CFRange? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeBitCast(value, to: AXValue.self)
        var range = CFRange()
        guard AXValueGetType(axValue) == .cfRange, AXValueGetValue(axValue, .cfRange, &range),
              range.location >= 0, range.location != NSNotFound, range.length >= 0 else { return nil }
        return range
    }

    private func markerLength(in element: AXUIElement, range: CFTypeRef) -> Int? {
        guard CFGetTypeID(range) == AXTextMarkerRangeGetTypeID(),
              let value = readParameterizedAttribute(element, lengthForTextMarkerRangeAttribute, range) as? NSNumber,
              value.intValue >= 0 else { return nil }
        return value.intValue
    }

    private func accessibilitySelection(
        startingAt focused: AXUIElement,
        treatsEmptyTextAreaAsUnavailable: Bool = false
    ) -> AccessibilitySelection {
        var element = focused
        var hasTextRange = false
        var hasCollapsedMarker = false
        var startedAtUnreliableEmptySelection = false
        // Web pages may report the selection on a focused document ancestor. Windows, applications, and object-selection controls act as traversal boundaries.
        for depth in 0...8 {
            let role = attribute(kAXRoleAttribute, from: element) as? String ?? ""
            let subrole = attribute(kAXSubroleAttribute, from: element) as? String ?? ""
            if role == kAXSecureTextFieldSubrole || subrole == kAXSecureTextFieldSubrole
                || (attribute(Self.protectedContentAttribute, from: element) as? NSNumber)?.boolValue == true {
                return .none
            }
            if role == kAXWindowRole || role == kAXApplicationRole { break }
            if Self.objectSelectionRoles.contains(role) {
                if depth == 0 { return .none }
                break
            }

            let rangeValue = attribute(kAXSelectedTextRangeAttribute, from: element)
            let range = rangeValue.flatMap(textRange(from:))
            let marker = attribute(selectedTextMarkerRangeAttribute, from: element)
            let length = marker.flatMap { markerLength(in: element, range: $0) }
            let reportsText = hasReportedTextRange(in: element, primary: range) || (length ?? 0) > 0
            let isUnreliableEmptySelection = treatsEmptyTextAreaAsUnavailable
                && (role == kAXTextAreaRole || role == "AXWebArea")
            if depth == 0, isUnreliableEmptySelection {
                startedAtUnreliableEmptySelection = true
            }
            let isCaret = !isUnreliableEmptySelection && Self.textInputRoles.contains(role) && range?.length == 0 && marker == nil
            if depth == 0, !reportsText, isCaret || (!isUnreliableEmptySelection && length == 0) { return .none }
            let skipUnreliableZeroLengthText = isUnreliableEmptySelection && !reportsText && (range?.length == 0 || length == 0)

            if !skipUnreliableZeroLengthText,
               (Self.textSelectionRoles.contains(role) || reportsText || marker != nil || role == kAXGroupRole || role == kAXScrollAreaRole),
               (length != 0 || reportsText),
               let text = selectedText(
                   from: element,
                   rangeValue: (Self.textSelectionRoles.contains(role) || reportsText) ? rangeValue : nil,
                   markerRangeValue: marker
               ) {
                return .text(SelectedText(
                    text: text,
                    appKitBounds: selectionBounds(
                        from: element,
                        rangeValue: range?.length == 0 ? nil : rangeValue,
                        markerRangeValue: length == 0 ? nil : marker
                    )
                ))
            }
            hasTextRange = hasTextRange || reportsText
            // Ancestor AXGroup nodes above a Monaco proxy AXTextArea also report zero-length markers while text is highlighted.
            hasCollapsedMarker = hasCollapsedMarker || (!startedAtUnreliableEmptySelection && !isUnreliableEmptySelection && length == 0)
            guard let parent = attribute(kAXParentAttribute, from: element),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = unsafeBitCast(parent, to: AXUIElement.self)
        }
        if hasTextRange { return .unreadableText }
        return hasCollapsedMarker ? .none : .unknown
    }

    private func focusedElement(applicationPID: pid_t) -> AXUIElement? {
        let application = AXUIElementCreateApplication(applicationPID)
        if let focused = attribute(kAXFocusedUIElementAttribute, from: application),
           CFGetTypeID(focused) == AXUIElementGetTypeID() {
            return unsafeBitCast(focused, to: AXUIElement.self)
        }

        let system = AXUIElementCreateSystemWide()
        guard let focused = attribute(kAXFocusedUIElementAttribute, from: system),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(focused, to: AXUIElement.self)
    }

    private func selectedText(
        from element: AXUIElement,
        rangeValue: CFTypeRef?,
        markerRangeValue: CFTypeRef?
    ) -> String? {
        if let value = attribute(kAXSelectedTextAttribute, from: element),
           let text = string(from: value),
           let normalized = SelectionTextDecoder.normalized(text) {
            return normalized
        }

        if let rangeValue {
            if let selectedValue = readParameterizedAttribute(element, kAXStringForRangeParameterizedAttribute, rangeValue),
               let text = string(from: selectedValue),
               let normalized = SelectionTextDecoder.normalized(text) {
                return normalized
            }

            if let range = textRange(from: rangeValue),
               let value = attribute(kAXValueAttribute, from: element),
               let text = string(from: value),
               let selected = SelectionTextDecoder.substring(text, utf16Range: range) {
                return selected
            }
        }

        if let markerRangeValue {
            if let selectedValue = readParameterizedAttribute(element, stringForTextMarkerRangeAttribute, markerRangeValue),
               let text = string(from: selectedValue),
               let normalized = SelectionTextDecoder.normalized(text) {
                return normalized
            }
        }
        return nil
    }

    private func selectionBounds(
        from element: AXUIElement,
        rangeValue: CFTypeRef?,
        markerRangeValue: CFTypeRef?
    ) -> CGRect? {
        if let rangeValue,
           let bounds = parameterizedBounds(
               from: element,
               attribute: kAXBoundsForRangeParameterizedAttribute,
               parameter: rangeValue
           ) {
            return appKitBounds(bounds)
        }
        if let markerRangeValue,
           let bounds = parameterizedBounds(
               from: element,
               attribute: boundsForTextMarkerRangeAttribute,
               parameter: markerRangeValue
           ) {
            return appKitBounds(bounds)
        }
        return nil
    }

    private func parameterizedBounds(
        from element: AXUIElement,
        attribute name: String,
        parameter: CFTypeRef
    ) -> CGRect? {
        guard let boundsValue = readParameterizedAttribute(element, name, parameter),
              CFGetTypeID(boundsValue) == AXValueGetTypeID() else { return nil }
        let axBounds = unsafeBitCast(boundsValue, to: AXValue.self)
        guard AXValueGetType(axBounds) == .cgRect else { return nil }
        var bounds = CGRect.zero
        guard AXValueGetValue(axBounds, .cgRect, &bounds), bounds.width > 0, bounds.height > 0 else { return nil }
        return bounds
    }

    private func appKitBounds(_ bounds: CGRect) -> CGRect {
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? NSScreen.main?.frame.maxY ?? 0
        return AccessibilityCoordinateSpace.appKitRect(
            fromAccessibility: bounds,
            primaryScreenMaxY: primaryMaxY
        )
    }

    private func attribute(_ name: String, from element: AXUIElement) -> CFTypeRef? {
        readAttribute(element, name)
    }

    private static func systemAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func systemParameterizedAttribute(_ element: AXUIElement, _ name: String, _ parameter: CFTypeRef) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &value) == .success else { return nil }
        return value
    }

    private func string(from value: CFTypeRef) -> String? {
        if let text = value as? String { return text }
        if let attributed = value as? NSAttributedString { return attributed.string }
        return nil
    }

    private func readUsingCopyFallback(
        applicationPID: pid_t,
        mode: CopyMode,
        rejectUnverifiableEditorMetadata: Bool = false
    ) async throws -> String {
        try await readUsingCopyFallback(
            pasteboard: .general,
            mode: mode,
            rejectUnverifiableEditorMetadata: rejectUnverifiableEditorMetadata,
            targetIsFrontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier == applicationPID },
            sendCopyShortcut: { await self.postShortcut(keyCode: UInt16(kVK_ANSI_C), to: applicationPID) }
        )
    }

    func readUsingCopyFallback(
        pasteboard: NSPasteboard,
        mode: CopyMode = .confirmedSelection,
        rejectUnverifiableEditorMetadata: Bool = false,
        targetIsFrontmost: () -> Bool,
        sendCopyShortcut: () async -> Bool
    ) async throws -> String {
        try Task.checkCancellation()
        guard targetIsFrontmost() else { throw SelectionReadError.noSelection }
        let acquiredLock = await MainActor.run { () -> Bool in
            guard !isCopyBusy else { return false }
            isCopyBusy = true
            return true
        }
        guard acquiredLock else { throw SelectionReadError.noSelection }
        defer { Task { @MainActor in self.isCopyBusy = false } }
        let loan = ClipboardOwnership.Loan(pasteboard)
        defer { withExtendedLifetime(loan) {} }
        let originalChangeCount = pasteboard.changeCount
        let snapshot = PasteboardSnapshot.capture(from: pasteboard)
        try Task.checkCancellation()
        guard targetIsFrontmost(), pasteboard.changeCount == originalChangeCount else {
            throw SelectionReadError.noSelection
        }
        let clearedChangeCount = pasteboard.clearForOwnWrite()
        var restoreChangeCount = clearedChangeCount
        defer { _ = snapshot.restore(to: pasteboard, ifUnchangedSince: restoreChangeCount) }
        // Pressing a closed Copy menu item can report success without copying, so only a posted Command-C counts as a copy request.
        guard await sendCopyShortcut() else { throw SelectionReadError.copyTimedOut }

        let started = ContinuousClock.now
        let allowsRetry = mode == .confirmedSelection
        let deadline = started.advanced(by: allowsRetry ? .milliseconds(2_400) : .milliseconds(500))
        let retryAt = started.advanced(by: .milliseconds(420))
        var sawPasteboardChange = false
        var retriedCopy = false
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(30))
            guard targetIsFrontmost() else { throw SelectionReadError.noSelection }
            let changeCount = pasteboard.changeCount
            if changeCount != clearedChangeCount {
                sawPasteboardChange = true
                restoreChangeCount = changeCount
                let containsFile = SelectionTextDecoder.containsFilePayload(pasteboard)
                let rejectedEditorCopy = SelectionTextDecoder.shouldRejectEditorCopy(
                    pasteboard,
                    rejectUnverifiable: rejectUnverifiableEditorMetadata
                )
                let text = (containsFile || rejectedEditorCopy) ? nil : SelectionTextDecoder.text(from: pasteboard)
                guard pasteboard.changeCount == changeCount else { continue }
                if containsFile || rejectedEditorCopy { throw SelectionReadError.noSelection }
                if let text {
                    try Task.checkCancellation()
                    guard targetIsFrontmost() else { throw SelectionReadError.noSelection }
                    return text
                }
            }
            if allowsRetry, !retriedCopy, ContinuousClock.now >= retryAt {
                retriedCopy = true
                _ = await sendCopyShortcut()
            }
        }

        if sawPasteboardChange { throw SelectionReadError.noSelection }
        throw SelectionReadError.copyTimedOut
    }

    func copyMenuState(application: AXUIElement, timeout: TimeInterval = 0.075) -> CopyMenuState {
        let clock = ProcessInfo.processInfo
        let deadline = clock.systemUptime + timeout
        func query(_ name: String, from element: AXUIElement) -> CFTypeRef? {
            let remaining = deadline - clock.systemUptime
            guard remaining > 0,
                  AXUIElementSetMessagingTimeout(element, Float(min(remaining, 0.02))) == .success else { return nil }
            return attribute(name, from: element)
        }
        guard let menuBarValue = query(kAXMenuBarAttribute, from: application),
              CFGetTypeID(menuBarValue) == AXUIElementGetTypeID() else { return .unknown }

        let menuBar = unsafeBitCast(menuBarValue, to: AXUIElement.self)
        var queue = [menuBar]
        var seen = Set<AXUIElement>()
        var index = 0
        var match: CopyMenuState?
        while index < queue.count {
            guard clock.systemUptime < deadline, seen.count < 500 else { return .unknown }
            let element = queue[index]
            index += 1
            guard seen.insert(element).inserted else { continue }

            if query(kAXRoleAttribute, from: element) as? String == kAXMenuItemRole,
               let command = query(kAXMenuItemCmdCharAttribute, from: element) as? String,
               command.caseInsensitiveCompare("c") == .orderedSame {
                guard let modifiers = query(kAXMenuItemCmdModifiersAttribute, from: element) as? NSNumber else { return .unknown }
                if modifiers.uint32Value == 0 {
                    guard match == nil, let enabled = query(kAXEnabledAttribute, from: element),
                          CFGetTypeID(enabled) == CFBooleanGetTypeID(),
                          let value = enabled as? NSNumber else { return .unknown }
                    match = value.boolValue ? .enabled : .disabled
                }
            }

            if let children = query(kAXChildrenAttribute, from: element) as? [AXUIElement] {
                queue.append(contentsOf: children)
            }
        }
        guard clock.systemUptime < deadline else { return .unknown }
        return match ?? .unknown
    }

    /// Marks key events simulated by Seven itself so the shortcut recorder window can recognize and ignore them.
    static let syntheticEventMarker: Int64 = 0x5356_5359  // "SVSY"

    static func isSynthetic(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == syntheticEventMarker
    }

    /// Reads the current selection for the floating badge off the main thread using bounded cross-process timeouts.
    func probeBubbleAccessibility(
        applicationPID: pid_t,
        at quartzPoint: CGPoint? = nil,
        fallbackPoints: [CGPoint] = [],
        isIgnoredChromeRole: (String) -> Bool = { _ in false },
        treatsEmptyTextAreaAsUnavailable: Bool = false
    ) -> BubbleAccessibilityResult {
        guard applicationPID > 0, AXIsProcessTrusted(), !Task.isCancelled else { return .blocked }
        let app = AXUIElementCreateApplication(applicationPID)
        AXUIElementSetMessagingTimeout(app, Self.bubbleMessagingTimeout)
        // Reading the application role prompts Chromium to materialize its web accessibility tree on demand without enabling screen-reader mode.
        _ = attribute(kAXRoleAttribute, from: app)

        func elementAt(_ point: CGPoint) -> AXUIElement? {
            var element: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &element) == .success else { return nil }
            return element
        }

        let hit = quartzPoint.flatMap(elementAt)
        var focused = asElement(attribute(kAXFocusedUIElementAttribute, from: app))
        if focused == nil, let systemFocused = asElement(attribute(kAXFocusedUIElementAttribute, from: AXUIElementCreateSystemWide())) {
            var owner: pid_t = 0
            if AXUIElementGetPid(systemFocused, &owner) == .success, owner == applicationPID {
                focused = systemFocused
            }
        }

        return probeBubbleAccessibility(
            hit: hit,
            focused: focused,
            fallbackHits: fallbackPoints.map { point in { elementAt(point) } },
            isIgnoredChromeRole: isIgnoredChromeRole,
            treatsEmptyTextAreaAsUnavailable: treatsEmptyTextAreaAsUnavailable
        )
    }

    func probeBubbleAccessibility(
        hit: AXUIElement?,
        focused: AXUIElement?,
        fallbackHits: [() -> AXUIElement?] = [],
        isIgnoredChromeRole: (String) -> Bool = { _ in false },
        treatsEmptyTextAreaAsUnavailable: Bool = false
    ) -> BubbleAccessibilityResult {
        let primary = probeBubbleAccessibilityCandidates(
            hit: hit,
            focused: focused,
            isIgnoredChromeRole: isIgnoredChromeRole,
            treatsEmptyTextAreaAsUnavailable: treatsEmptyTextAreaAsUnavailable
        )
        guard primary == .unavailable, !fallbackHits.isEmpty else { return primary }
        // When a drag ends slightly past a PDF or document line edge, hit-testing the midpoint or drag origin reaches the AXStaticText leaf without touching the pasteboard.
        for nextHit in fallbackHits {
            guard !Task.isCancelled else { return .blocked }
            guard let fallbackHit = nextHit() else { continue }
            if let hit, CFEqual(fallbackHit, hit) { continue }
            let fallback = probeBubbleAccessibilityCandidates(
                hit: fallbackHit,
                focused: nil,
                isIgnoredChromeRole: isIgnoredChromeRole,
                treatsEmptyTextAreaAsUnavailable: treatsEmptyTextAreaAsUnavailable
            )
            switch fallback {
            case .text, .blocked:
                return fallback
            case .none, .unavailable:
                continue
            }
        }
        return .unavailable
    }

    private func probeBubbleAccessibilityCandidates(
        hit: AXUIElement?,
        focused: AXUIElement?,
        isIgnoredChromeRole: (String) -> Bool,
        treatsEmptyTextAreaAsUnavailable: Bool
    ) -> BubbleAccessibilityResult {
        var candidates: [(element: AXUIElement, role: String, isFocusedLeaf: Bool)] = []
        for (chainIndex, leaf) in [hit, focused].enumerated() {
            var current = leaf
            for depth in 0..<10 {
                guard !Task.isCancelled else { return .blocked }
                guard let node = current else { break }
                let isFocusedLeaf = focused.map { CFEqual(node, $0) } == true
                if let existingIndex = candidates.firstIndex(where: { CFEqual($0.element, node) }) {
                    if isFocusedLeaf { candidates[existingIndex].isFocusedLeaf = true }
                    break
                }
                guard let attrs = readAncestryAttributes(from: node) else { break }
                let role = attrs.role
                if role == kAXSecureTextFieldSubrole || attrs.subrole == kAXSecureTextFieldSubrole || attrs.isProtected {
                    return .blocked
                }
                if chainIndex == 0, depth == 0, isIgnoredChromeRole(role) {
                    return .blocked
                }
                if role == kAXWindowRole || role == kAXApplicationRole { break }
                candidates.append((node, role, isFocusedLeaf))
                if role == "AXWebArea" { break }
                current = attrs.parent
            }
        }

        for candidate in candidates {
            guard !Task.isCancelled else { return .blocked }
            if Self.objectSelectionRoles.contains(candidate.role) {
                if candidate.isFocusedLeaf { return .none }
                continue
            }
            let rangeValue = attribute(kAXSelectedTextRangeAttribute, from: candidate.element)
            let range = rangeValue.flatMap(textRange(from:))
            let marker = attribute(selectedTextMarkerRangeAttribute, from: candidate.element)
            let markerCount = marker.flatMap { markerLength(in: candidate.element, range: $0) }
            let reportsText = hasReportedTextRange(in: candidate.element, primary: range) || (markerCount ?? 0) > 0
            let isUnreliableEmptySelection = treatsEmptyTextAreaAsUnavailable
                && (candidate.role == kAXTextAreaRole || candidate.role == "AXWebArea")
            if candidate.isFocusedLeaf, !reportsText, !isUnreliableEmptySelection,
               (Self.textInputRoles.contains(candidate.role) && range?.length == 0 && marker == nil) || markerCount == 0 {
                return .none
            }
            let skipUnreliableZeroLengthText = isUnreliableEmptySelection && !reportsText && (range?.length == 0 || markerCount == 0)
            let canQuerySelectedText = !skipUnreliableZeroLengthText
                && (Self.textSelectionRoles.contains(candidate.role)
                    || reportsText
                    || marker != nil
                    || candidate.role == kAXGroupRole
                    || candidate.role == kAXScrollAreaRole)
            if canQuerySelectedText,
               (markerCount != 0 || reportsText),
               let text = selectedText(
                   from: candidate.element,
                   rangeValue: (Self.textSelectionRoles.contains(candidate.role) || reportsText) ? rangeValue : nil,
                   markerRangeValue: marker
               ) {
                return .text(SelectedText(
                    text: text,
                    appKitBounds: selectionBounds(
                        from: candidate.element,
                        rangeValue: range?.length == 0 ? nil : rangeValue,
                        markerRangeValue: markerCount == 0 ? nil : marker
                    )
                ))
            }
        }
        return .unavailable
    }

    private func readAncestryAttributes(from node: AXUIElement) -> (role: String, subrole: String, parent: AXUIElement?, isProtected: Bool)? {
        if usesCustomAttributeReader {
            let role = attribute(kAXRoleAttribute, from: node) as? String ?? ""
            let subrole = attribute(kAXSubroleAttribute, from: node) as? String ?? ""
            let parent = asElement(attribute(kAXParentAttribute, from: node))
            let isProtected = (attribute(Self.protectedContentAttribute, from: node) as? NSNumber)?.boolValue == true
            return (role, subrole, parent, isProtected)
        }
        AXUIElementSetMessagingTimeout(node, Self.bubbleMessagingTimeout)
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(node, Self.bubbleAncestryAttributes, [], &values) == .success,
              let attrs = values as? [AnyObject], attrs.count == 4 else { return nil }
        return (
            role: attrs[0] as? String ?? "",
            subrole: attrs[1] as? String ?? "",
            parent: asElement(attrs[2]),
            isProtected: (attrs[3] as? NSNumber)?.boolValue == true
        )
    }

    func focusedWindowFrame(applicationPID: pid_t) -> CGRect? {
        guard applicationPID > 0, AXIsProcessTrusted(), !Task.isCancelled else { return nil }
        let app = AXUIElementCreateApplication(applicationPID)
        AXUIElementSetMessagingTimeout(app, Self.bubbleMessagingTimeout)
        guard let window = asElement(attribute(kAXFocusedWindowAttribute, from: app))
            ?? asElement(attribute(kAXMainWindowAttribute, from: app)),
              !Task.isCancelled else { return nil }
        AXUIElementSetMessagingTimeout(window, Self.bubbleMessagingTimeout)
        guard let posVal = attribute(kAXPositionAttribute, from: window),
              !Task.isCancelled,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              let sizeVal = attribute(kAXSizeAttribute, from: window),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(posVal, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeBitCast(sizeVal, to: AXValue.self), .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    func elementRole(applicationPID: pid_t, at quartzPoint: CGPoint) -> String? {
        guard applicationPID > 0, AXIsProcessTrusted(), !Task.isCancelled else { return nil }
        let app = AXUIElementCreateApplication(applicationPID)
        AXUIElementSetMessagingTimeout(app, Self.bubbleMessagingTimeout)
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(quartzPoint.x), Float(quartzPoint.y), &element) == .success,
              let element, !Task.isCancelled else { return nil }
        AXUIElementSetMessagingTimeout(element, Self.bubbleMessagingTimeout)
        return attribute(kAXRoleAttribute, from: element) as? String
    }

    /// Scans the standard top-level menus (Edit first) for the unmodified Command-C menu item within a total time budget.
    func probeCopyMenuItem(applicationPID: pid_t, timeout: TimeInterval = 0.15) -> CopyMenuProbe {
        guard applicationPID > 0, AXIsProcessTrusted(), !Task.isCancelled else { return .unavailable }
        return probeCopyMenuItem(application: AXUIElementCreateApplication(applicationPID), timeout: timeout)
    }

    func probeCopyMenuItem(application: AXUIElement, timeout: TimeInterval = 0.15) -> CopyMenuProbe {
        let clock = ProcessInfo.processInfo
        let deadline = clock.systemUptime + timeout
        func remainingTimeout() -> Float? {
            guard !Task.isCancelled else { return nil }
            let remaining = deadline - clock.systemUptime
            guard remaining > 0 else { return nil }
            return Float(min(remaining, Double(Self.bubbleMessagingTimeout)))
        }
        func query(_ name: String, from element: AXUIElement) -> CFTypeRef? {
            guard let slice = remainingTimeout() else { return nil }
            if !usesCustomAttributeReader {
                guard AXUIElementSetMessagingTimeout(element, slice) == .success else { return nil }
            }
            return attribute(name, from: element)
        }
        func readShortcutAttributes(from item: AXUIElement) -> (cmdChar: String, modifiers: UInt32, enabled: Bool?)? {
            guard let slice = remainingTimeout() else { return nil }
            if usesCustomAttributeReader {
                guard let cmdChar = attribute(kAXMenuItemCmdCharAttribute, from: item) as? String,
                      let modifiers = (attribute(kAXMenuItemCmdModifiersAttribute, from: item) as? NSNumber)?.uint32Value else {
                    return nil
                }
                let rawEnabled = attribute(kAXEnabledAttribute, from: item)
                let enabled: Bool?
                if let rawEnabled, CFGetTypeID(rawEnabled) == CFBooleanGetTypeID(), let value = rawEnabled as? NSNumber {
                    enabled = value.boolValue
                } else {
                    enabled = nil
                }
                return (cmdChar, modifiers, enabled)
            }
            guard AXUIElementSetMessagingTimeout(item, slice) == .success else { return nil }
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(item, Self.copyMenuShortcutAttributes, [], &values) == .success,
                  let attrs = values as? [AnyObject], attrs.count == 3,
                  let cmdChar = attrs[0] as? String,
                  let modifiers = (attrs[1] as? NSNumber)?.uint32Value else { return nil }
            let enabled: Bool?
            if CFGetTypeID(attrs[2]) == CFBooleanGetTypeID(), let value = attrs[2] as? NSNumber {
                enabled = value.boolValue
            } else {
                enabled = nil
            }
            return (cmdChar, modifiers, enabled)
        }

        guard let menuBar = asElement(query(kAXMenuBarAttribute, from: application)) else { return .unavailable }
        guard let topItems = query(kAXChildrenAttribute, from: menuBar) as? [AXUIElement], topItems.count > 1 else {
            return .unavailable
        }
        // Standard macOS menu order: Apple(0), App(1), File(2), Edit(3). Check Edit first to hit in one pass.
        let probeOrder = [3, 2, 4, 1].filter { $0 < topItems.count }
        for index in probeOrder {
            guard remainingTimeout() != nil else { return .unavailable }
            let barItem = topItems[index]
            guard let menus = query(kAXChildrenAttribute, from: barItem) as? [AXUIElement],
                  let menu = menus.first else { continue }
            guard let items = query(kAXChildrenAttribute, from: menu) as? [AXUIElement] else { continue }
            for item in items.prefix(40) {
                guard remainingTimeout() != nil else { return .unavailable }
                guard let shortcut = readShortcutAttributes(from: item),
                      shortcut.cmdChar.caseInsensitiveCompare("c") == .orderedSame,
                      shortcut.modifiers == 0 else { continue }
                guard let enabled = shortcut.enabled else { return .unavailable }
                return enabled ? .enabled(item) : .disabled
            }
        }
        return .unavailable
    }

    @discardableResult
    static func pressMenuItem(_ item: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(item, bubbleMessagingTimeout)
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    /// Compact, bounded lossless clipboard copy fallback used by the floating selection badge.
    /// Never spawns post-cancellation or post-timeout restore tasks that could overwrite subsequent user copies.
    @MainActor
    func readBubbleUsingClipboardFallback(
        applicationPID: pid_t,
        command: BubbleCopyCommand,
        waitModifiers: Bool,
        rejectUnverifiableEditorMetadata: Bool = false,
        pasteboard: NSPasteboard = .general,
        maxSnapshotBytes: Int = PasteboardSnapshot.defaultBubbleSnapshotByteLimit,
        menuWait: Duration = .milliseconds(120),
        keyWait: Duration = .milliseconds(160),
        targetIsFrontmost: @escaping @MainActor () -> Bool = { false },
        pressMenu: @escaping (AXUIElement) -> Bool = { SelectionReader.pressMenuItem($0) },
        sendCopyShortcut: (() async -> Bool)? = nil,
        beforeRestore: (@MainActor () -> Void)? = nil
    ) async -> String? {
        guard command.plan != .skip, !isCopyBusy else { return nil }
        isCopyBusy = true
        defer { isCopyBusy = false }

        guard !Task.isCancelled, targetIsFrontmost() else { return nil }
        let loan = ClipboardOwnership.Loan(pasteboard)
        defer { withExtendedLifetime(loan) {} }
        let beforeSnapshotCount = pasteboard.changeCount
        guard let snapshot = PasteboardSnapshot.capture(from: pasteboard, maxBytes: maxSnapshotBytes),
              pasteboard.changeCount == beforeSnapshotCount else {
            return nil
        }
        let beforeCount = beforeSnapshotCount
        let cancelState = BubbleCopyCancelState(pasteboard: pasteboard)
        return await withTaskCancellationHandler {
            await executeBubbleClipboardFallback(
                applicationPID: applicationPID,
                command: command,
                waitModifiers: waitModifiers,
                rejectUnverifiableEditorMetadata: rejectUnverifiableEditorMetadata,
                pasteboard: pasteboard,
                snapshot: snapshot,
                beforeCount: beforeCount,
                cancelState: cancelState,
                menuWait: menuWait,
                keyWait: keyWait,
                targetIsFrontmost: targetIsFrontmost,
                pressMenu: pressMenu,
                sendCopyShortcut: sendCopyShortcut,
                beforeRestore: beforeRestore
            )
        } onCancel: {
            // Capture pasteboard changeCount synchronously at cancellation so post-cancel writes are never claimed.
            cancelState.recordCancellation()
        }
    }

    @MainActor
    private func executeBubbleClipboardFallback(
        applicationPID: pid_t,
        command: BubbleCopyCommand,
        waitModifiers: Bool,
        rejectUnverifiableEditorMetadata: Bool,
        pasteboard: NSPasteboard,
        snapshot: PasteboardSnapshot,
        beforeCount: Int,
        cancelState: BubbleCopyCancelState,
        menuWait: Duration,
        keyWait: Duration,
        targetIsFrontmost: @escaping @MainActor () -> Bool,
        pressMenu: @escaping (AXUIElement) -> Bool,
        sendCopyShortcut: (() async -> Bool)?,
        beforeRestore: (@MainActor () -> Void)?
    ) async -> String? {
        var copyDispatched = false
        var attemptedRestore = false

        func restoreCapturedWrite(deliverText: Bool, expectedCopiedCount: Int? = nil) -> String? {
            guard !attemptedRestore else { return nil }
            attemptedRestore = true
            let copiedCount = expectedCopiedCount ?? pasteboard.changeCount
            guard copiedCount != beforeCount, pasteboard.changeCount == copiedCount else { return nil }
            let isSensitiveOrTransient = PasteboardSnapshot.containsSensitiveOrTransientPayload(pasteboard)
            let containsFile = SelectionTextDecoder.containsFilePayload(pasteboard)
            let rejectedEditorCopy = SelectionTextDecoder.shouldRejectEditorCopy(
                pasteboard,
                rejectUnverifiable: rejectUnverifiableEditorMetadata
            )
            let text: String?
            if deliverText && !Task.isCancelled && targetIsFrontmost() && !isSensitiveOrTransient && !containsFile && !rejectedEditorCopy {
                text = SelectionTextDecoder.text(from: pasteboard)
            } else {
                text = nil
            }
            beforeRestore?()
            // Abort without retrying if another write arrived while reading or building restore items.
            guard pasteboard.changeCount == copiedCount else { return nil }
            guard !isSensitiveOrTransient, targetIsFrontmost() else { return nil }
            let restored = snapshot.restore(
                to: pasteboard,
                ifUnchangedSince: copiedCount,
                markTransient: true,
                requireAllTypes: true
            )
            guard restored, deliverText, !Task.isCancelled, targetIsFrontmost() else { return nil }
            return text
        }

        func finishWait(result: PasteboardWaitResult) -> String? {
            switch result {
            case .changedBeforeCancel(let count):
                return restoreCapturedWrite(deliverText: !Task.isCancelled, expectedCopiedCount: count)
            case .cancelledWithoutPriorWrite, .timedOutOrLostFocus:
                return nil
            }
        }

        defer {
            // Only clean up a write already observed at or before cancellation, never a post-cancel write.
            if copyDispatched && !attemptedRestore {
                if let cancelledCount = cancelState.cancelledChangeCount {
                    if cancelledCount != beforeCount {
                        _ = restoreCapturedWrite(deliverText: false, expectedCopiedCount: cancelledCount)
                    }
                } else if !Task.isCancelled && pasteboard.changeCount != beforeCount {
                    _ = restoreCapturedWrite(deliverText: false)
                }
            }
        }

        let allowsKeystroke = command.plan == .menuPressThenKey || command.plan == .keyOnly
        if let menuItem = command.menuItem, command.plan == .menuPress || command.plan == .menuPressThenKey {
            guard !Task.isCancelled, targetIsFrontmost(), pasteboard.changeCount == beforeCount else { return nil }
            let pressed = pressMenu(menuItem)
            guard pressed else {
                // Failed menu press accompanied by a pasteboard change belongs to another writer; abort without touching it.
                guard pasteboard.changeCount == beforeCount else { return nil }
                if !allowsKeystroke { return nil }
                return await fallbackToKeystroke()
            }
            copyDispatched = true
            if let cancelledCount = cancelState.cancelledChangeCount {
                if cancelledCount != beforeCount {
                    return restoreCapturedWrite(deliverText: false, expectedCopiedCount: cancelledCount)
                }
                return nil
            }
            if pasteboard.changeCount != beforeCount {
                return restoreCapturedWrite(deliverText: !Task.isCancelled)
            }
            let wait = allowsKeystroke ? menuWait : keyWait
            let waitResult = await waitForPasteboardChange(
                pasteboard,
                from: beforeCount,
                timeout: wait,
                cancelState: cancelState,
                targetIsFrontmost: targetIsFrontmost
            )
            if let text = finishWait(result: waitResult) { return text }
            if attemptedRestore || cancelState.cancelledChangeCount != nil || Task.isCancelled { return nil }
            // Menu press wait expired without a write; end its restore eligibility before any keystroke fallback.
            copyDispatched = false
        }

        return await fallbackToKeystroke()

        func fallbackToKeystroke() async -> String? {
            guard allowsKeystroke, !Task.isCancelled, cancelState.cancelledChangeCount == nil,
                  targetIsFrontmost(), pasteboard.changeCount == beforeCount else {
                return nil
            }
            if waitModifiers {
                await waitForPhysicalModifiersRelease()
            }
            guard !Task.isCancelled, cancelState.cancelledChangeCount == nil,
                  targetIsFrontmost(), pasteboard.changeCount == beforeCount else { return nil }
            let sendKey: () async -> Bool = sendCopyShortcut ?? {
                await self.postShortcut(keyCode: UInt16(kVK_ANSI_C), to: applicationPID)
            }
            let sent = await sendKey()
            guard sent else { return nil }
            copyDispatched = true
            if let cancelledCount = cancelState.cancelledChangeCount {
                if cancelledCount != beforeCount {
                    return restoreCapturedWrite(deliverText: false, expectedCopiedCount: cancelledCount)
                }
                return nil
            }
            if pasteboard.changeCount != beforeCount {
                return restoreCapturedWrite(deliverText: !Task.isCancelled)
            }
            let waitResult = await waitForPasteboardChange(
                pasteboard,
                from: beforeCount,
                timeout: keyWait,
                cancelState: cancelState,
                targetIsFrontmost: targetIsFrontmost
            )
            let text = finishWait(result: waitResult)
            if !attemptedRestore && cancelState.cancelledChangeCount == nil && !Task.isCancelled {
                copyDispatched = false
            }
            return text
        }
    }

    private enum PasteboardWaitResult {
        case changedBeforeCancel(Int)
        case cancelledWithoutPriorWrite
        case timedOutOrLostFocus
    }

    private final class BubbleCopyCancelState: @unchecked Sendable {
        private let lock = NSLock()
        private let pasteboard: NSPasteboard
        private var storedChangeCount: Int?

        init(pasteboard: NSPasteboard) {
            self.pasteboard = pasteboard
        }

        var cancelledChangeCount: Int? {
            lock.lock()
            defer { lock.unlock() }
            return storedChangeCount
        }

        func recordCancellation() {
            let count = pasteboard.changeCount
            lock.lock()
            defer { lock.unlock() }
            if storedChangeCount == nil { storedChangeCount = count }
        }
    }

    @MainActor
    private func waitForPasteboardChange(
        _ pasteboard: NSPasteboard,
        from initialCount: Int,
        timeout: Duration,
        cancelState: BubbleCopyCancelState,
        targetIsFrontmost: @MainActor () -> Bool
    ) async -> PasteboardWaitResult {
        func checkState() -> PasteboardWaitResult? {
            if let cancelledCount = cancelState.cancelledChangeCount {
                return cancelledCount != initialCount
                    ? .changedBeforeCancel(cancelledCount)
                    : .cancelledWithoutPriorWrite
            }
            if Task.isCancelled { return .cancelledWithoutPriorWrite }
            let current = pasteboard.changeCount
            if current != initialCount { return .changedBeforeCancel(current) }
            if !targetIsFrontmost() { return .timedOutOrLostFocus }
            return nil
        }

        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if let resolved = checkState() { return resolved }
            try? await Task.sleep(for: .milliseconds(15))
            if let resolved = checkState() { return resolved }
        }
        return checkState() ?? .timedOutOrLostFocus
    }

    @MainActor
    private func waitForPhysicalModifiersRelease(timeout: Duration = .milliseconds(220)) async {
        let watched: CGEventFlags = [.maskShift, .maskAlternate, .maskControl, .maskCommand]
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if CGEventSource.flagsState(.hidSystemState).intersection(watched).isEmpty { return }
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    private func asElement(_ raw: CFTypeRef?) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXUIElement.self)
    }

    private func postShortcut(keyCode: UInt16, to applicationPID: pid_t) async -> Bool {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: false) else {
            return false
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
        down.postToPid(applicationPID)
        try? await Task.sleep(for: .milliseconds(14))
        up.postToPid(applicationPID)
        return true
    }
}
