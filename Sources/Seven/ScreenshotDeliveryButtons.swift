import AppKit

@MainActor final class ScreenshotDeliveryButtons: NSStackView {
    private var targets: [ScreenshotDeliveryTarget] = []
    private var choose: ((ScreenshotDeliveryTarget, NSButton) -> Void)?
    private var exitObserver: NSObjectProtocol?
    private var busy = false

    convenience init() {
        self.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = Design.ScreenshotEditor.toolbarItemSpacing
    }

    func setTargets(_ targets: [ScreenshotDeliveryTarget], choose: @escaping (ScreenshotDeliveryTarget, NSButton) -> Void) {
        self.targets = targets
        self.choose = choose
        removeAllArrangedSubviews()
        for (index, target) in targets.enumerated() {
            let button = ScreenshotToolbarButton(symbol: "app", title: "", target: self, action: #selector(selectTarget))
            if let icon = target.icon.copy() as? NSImage {
                icon.size = CGSize(width: 22, height: 22)
                icon.isTemplate = false
                button.image = icon
            }
            button.tag = index
            button.refusesFirstResponder = true
            addArrangedSubview(button)
        }
        refresh()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let exitObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(exitObserver)
            self.exitObserver = nil
        }
        guard window != nil else { return }
        exitObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    func setBusy(_ value: Bool) {
        busy = value
        refresh()
    }

    func refresh() {
        for (view, target) in zip(arrangedSubviews, targets) {
            guard let button = view as? NSButton else { continue }
            button.updateLocalizedLabel(L10n.format("capture.deliver.toApp", target.name))
            button.isEnabled = !busy && target.isRunning()
        }
    }

    @objc private func selectTarget(_ button: NSButton) {
        guard !busy, targets.indices.contains(button.tag), targets[button.tag].isRunning() else { return }
        choose?(targets[button.tag], button)
    }
}
