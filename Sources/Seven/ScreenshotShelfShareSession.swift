import AppKit

/// Shows the system's Share menu for copies of shelf entries and keeps the copies while something receives them.
@MainActor
final class ScreenshotShelfShareSession: NSObject, @preconcurrency NSSharingServicePickerDelegate {
    private let exports: [ScreenshotShelfDragExport]
    private var onFinish: ((_ chosen: Bool) -> Void)?
    private var picker: NSSharingServicePicker?

    init(exports: [ScreenshotShelfDragExport], onFinish: @escaping (_ chosen: Bool) -> Void) {
        self.exports = exports
        self.onFinish = onFinish
    }

    func show(from view: NSView) {
        let picker = NSSharingServicePicker(items: exports.flatMap(\.shareItems))
        picker.delegate = self
        self.picker = picker
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        finish(chosen: service != nil)
    }

    /// Closes the menu if it is still open; a choice already made goes on.
    func cancel() {
        guard onFinish != nil else { return }
        picker?.close()
        finish(chosen: false)
    }

    private func finish(chosen: Bool) {
        guard let onFinish else { return }
        self.onFinish = nil
        exports.forEach { chosen ? $0.retainForReceiver() : $0.cancel() }
        onFinish(chosen)
    }
}
