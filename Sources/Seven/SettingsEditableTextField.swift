import AppKit
import SwiftUI

struct SettingsEditableTextField: NSViewRepresentable {
    enum Style {
        case regular
        case key(revealed: Bool)
    }

    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Binding var text: String
    let title: String
    var placeholder = ""
    var style: Style = .regular
    var autofocus = false
    var onSubmit: () -> Void = {}
    var onEndEditing: () -> Void = {}
    var onEditingChange: (Bool) -> Void = { _ in }

    static var keyHeight: CGFloat { NSLayoutManager().defaultLineHeight(for: Design.Settings.controlFont) * 2 + Design.Space.m }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field: NSTextField
        if case .key(revealed: false) = style {
            field = SecureTextField()
        } else {
            let textField = TextField()
            textField.autofocus = autofocus
            field = textField
        }
        field.delegate = context.coordinator
        field.controlSize = .regular
        field.font = Design.Settings.controlFont
        field.bezelStyle = .roundedBezel
        field.focusRingType = .none
        if case .key = style {
            field.maximumNumberOfLines = 2
            field.lineBreakMode = .byCharWrapping
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.cell?.usesSingleLineMode = false
        } else {
            field.cell?.isScrollable = true
            field.cell?.usesSingleLineMode = true
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        field.isEnabled = isEnabled
        field.setAccessibilityLabel(title)
        (field.cell as? ThemedEditorCell)?.palette = theme
        field.applyTheme(theme, placeholder: placeholder)
        let hasMarkedText = (field.currentEditor() as? NSTextView)?.hasMarkedText() == true
        if !hasMarkedText, field.stringValue != text { field.stringValue = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        let width = proposal.width ?? nsView.fittingSize.width
        if case .key = style { return CGSize(width: width, height: Self.keyHeight) }
        return CGSize(width: width, height: Design.Settings.controlHeight)
    }

    static func dismantleNSView(_ nsView: NSTextField, coordinator: Coordinator) {
        nsView.delegate = nil
    }

    private final class TextField: NSTextField {
        var autofocus = false

        override class var cellClass: AnyClass? {
            get { TextFieldCell.self }
            set {}
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if autofocus { requestFocusAfterAttachingToWindow() }
        }
    }

    private final class SecureTextField: NSSecureTextField {
        override class var cellClass: AnyClass? {
            get { SecureTextFieldCell.self }
            set {}
        }
    }

    @MainActor
    private protocol ThemedEditorCell: AnyObject {
        var palette: ThemePalette { get set }
    }

    // AppKit sets up the shared field editor when focus arrives, before the editing delegate is notified;
    // apply the caret and selection colors there so the first focus and any auto-selected text match the theme.
    private final class TextFieldCell: NSTextFieldCell, ThemedEditorCell {
        var palette = ThemePalette.system

        override func setUpFieldEditorAttributes(_ textObj: NSText) -> NSText {
            let editor = super.setUpFieldEditorAttributes(textObj)
            (editor as? NSTextView)?.applyThemeSelection(palette)
            return editor
        }
    }

    private final class SecureTextFieldCell: NSSecureTextFieldCell, ThemedEditorCell {
        var palette = ThemePalette.system

        override func setUpFieldEditorAttributes(_ textObj: NSText) -> NSText {
            let editor = super.setUpFieldEditorAttributes(textObj)
            (editor as? NSTextView)?.applyThemeSelection(palette)
            return editor
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SettingsEditableTextField

        init(_ parent: SettingsEditableTextField) { self.parent = parent }

        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.onEditingChange(true)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            parent.onEditingChange(false)
            parent.onEndEditing()
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { parent.text = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            parent.onSubmit()
            return true
        }
    }
}
