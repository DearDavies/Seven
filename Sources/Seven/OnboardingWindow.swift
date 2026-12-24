import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private let permissionGuide: PermissionGuide
    private let flow: OnboardingFlow
    private let didClose: () -> Void

    init(flow: OnboardingFlow, window: NSWindow, permissionGuide: PermissionGuide,
         didClose: @escaping () -> Void) {
        self.flow = flow
        self.permissionGuide = permissionGuide
        self.didClose = didClose
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.delegate = self
    }

    convenience init(flow: OnboardingFlow, launchAtLogin: LaunchAtLoginController,
                     shortcuts: OnboardingShortcuts, didClose: @escaping () -> Void) {
        let window = Self.makeWindow()
        self.init(flow: flow, window: window, permissionGuide: .shared,
                  didClose: didClose)
        refreshInterfaceLanguage()
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        let view = OnboardingView(
            launchAtLogin: launchAtLogin,
            flow: flow,
            shortcuts: shortcuts,
            authorize: { [weak self] in self?.authorize($0) },
            advance: { [weak self] in self?.advance() }
        )
        // Reserve space for wrapped titles and shortcut rows before the user turns the page.
        var size = Design.Onboarding.contentSize
        let quickStart = ChromeHostingView(content: view.layout(for: .quickStart).frame(width: size.width))
        size.height = max(size.height, quickStart.fittingSize.height.rounded(.up))
        window.setContentSize(size)
        let hostingView = ChromeHostingView(content: view)
        hostingView.sizingOptions = []
        window.contentView = hostingView
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    static func makeWindow() -> NSWindow {
        OnboardingWindow(
            contentRect: NSRect(origin: .zero, size: Design.Onboarding.contentSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func refreshInterfaceLanguage() {
        window?.title = L10n.text("onboarding.welcome")
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // The close button and Esc go through native performClose; app termination or system relaunch is not recorded as completion here.
        flow.finish()
        return true
    }

    func windowWillClose(_ notification: Notification) {
        permissionGuide.close(ifOwnedBy: self)
        didClose()
    }

    func authorize(_ permission: PermissionGuide.Permission) {
        permissionGuide.authorize(permission, owner: self)
    }

    func advance() {
        if flow.page == .permissions { permissionGuide.close(ifOwnedBy: self) }
        flow.advance { window?.close() }
    }
}

private final class OnboardingWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == UInt16(kVK_Escape) {
            performClose(nil)
            return
        }
        super.sendEvent(event)
    }
}
