import AppKit
import Quartz

/// Feeds the system's Quick Look panel with the shelf's entries, so Space shows any of them as Finder would.
@MainActor
final class ScreenshotShelfQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// One entry for the panel: its file, under the name the shelf shows rather than the file's own.
    final class Item: NSObject, QLPreviewItem {
        let id: UUID
        let previewItemURL: URL?
        let previewItemTitle: String?

        init(id: UUID, url: URL, title: String) {
            self.id = id
            previewItemURL = url
            previewItemTitle = title
        }
    }

    private(set) var items: [Item] = []
    /// Keys the panel leaves alone go to the shelf; true when it took one.
    var onKey: (NSEvent) -> Bool = { _ in false }
    /// The card an entry's preview grows out of and shrinks back into, on screen.
    var sourceFrame: (UUID) -> CGRect = { _ in .zero }
    var transitionImage: (UUID) -> NSImage? = { _ in nil }
    /// The panel moved to another entry with its own arrow keys.
    var onMove: (UUID) -> Void = { _ in }
    private var observation: NSKeyValueObservation?
    /// Off in tests, which list the entries without putting the system's panel on screen.
    var presentsPanel = true

    var shownID: UUID? {
        guard let panel = Self.openPanel, panel.currentPreviewItemIndex >= 0, panel.currentPreviewItemIndex < items.count else { return nil }
        return items[panel.currentPreviewItemIndex].id
    }

    /// The panel when it is on screen; asking for it otherwise would create it.
    static var openPanel: QLPreviewPanel? {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else { return nil }
        return panel
    }

    /// Lists `items` and shows the one with `id`, opening the panel if it is closed.
    func show(_ items: [Item], at id: UUID, level: NSWindow.Level) {
        self.items = items
        guard presentsPanel, let index = items.firstIndex(where: { $0.id == id }), let shared = QLPreviewPanel.shared() else { return }
        // Above the shelf, which floats over other windows.
        shared.level = NSWindow.Level(rawValue: level.rawValue + 1)
        if shared.isVisible {
            shared.reloadData()
            shared.currentPreviewItemIndex = index
        } else {
            shared.updateController()
            shared.currentPreviewItemIndex = index
            // Ordered in without the keyboard, which stays with the shelf.
            shared.orderFront(nil)
        }
    }

    func close() {
        guard presentsPanel else { items = []; return }
        Self.openPanel?.orderOut(nil)
    }

    func attach(to panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
        observation = panel.observe(\.currentPreviewItemIndex) { [weak self] panel, _ in
            MainActor.assumeIsolated {
                guard let self, panel.currentPreviewItemIndex >= 0, panel.currentPreviewItemIndex < self.items.count else { return }
                self.onMove(self.items[panel.currentPreviewItemIndex].id)
            }
        }
    }

    func detach(from panel: QLPreviewPanel) {
        observation = nil
        panel.dataSource = nil
        panel.delegate = nil
        items = []
    }

    // MARK: QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { items.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { items.indices.contains(index) ? items[index] : nil }
    }

    // MARK: QLPreviewPanelDelegate

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        MainActor.assumeIsolated { event.type == .keyDown && onKey(event) }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        MainActor.assumeIsolated { (item as? Item).map { sourceFrame($0.id) } ?? .zero }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, transitionImageFor item: (any QLPreviewItem)!,
                                  contentRect: UnsafeMutablePointer<NSRect>!) -> Any! {
        MainActor.assumeIsolated { (item as? Item).flatMap { transitionImage($0.id) } }
    }
}
