import AppKit
import SwiftUI
import XCTest
@testable import Seven

@MainActor
final class MacOS15SettingsMenuReproTests: XCTestCase {
    private func pumpRunLoop(_ seconds: TimeInterval = 0.15) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants)
    }

    func testHistoryPaneGroupedFormFixedPickerLayoutAndResize() throws {
        _ = NSApplication.shared
        let state = HistoryPaneReproState()
        let root = NSHostingView(rootView: HistoryPaneReproFixture(state: state))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Design.Settings.windowWidth, height: 480),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer { window.close() }

        window.orderFrontRegardless()
        root.layoutSubtreeIfNeeded()
        pumpRunLoop()

        for width in [CGFloat(320), CGFloat(560), CGFloat(260), Design.Settings.windowWidth] {
            window.setContentSize(NSSize(width: width, height: 480))
            root.layoutSubtreeIfNeeded()
            pumpRunLoop(0.08)
        }

        state.retention = .unlimited
        root.layoutSubtreeIfNeeded()
        pumpRunLoop()

        let button = try XCTUnwrap(descendants(root).compactMap { $0 as? NSPopUpButton }.first)
        XCTAssertEqual(button.selectedItem?.title, HistoryRetention.unlimited.title)
    }

    func testServicePageNestedMenuLayoutAndWidthChanges() throws {
        _ = NSApplication.shared
        let state = ServicePageReproState()
        let root = NSHostingView(rootView: ServicePageReproFixture(state: state))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Design.Settings.windowWidth, height: 560),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer { window.close() }

        window.orderFrontRegardless()
        root.layoutSubtreeIfNeeded()
        pumpRunLoop()

        for width in [CGFloat(360), CGFloat(620), CGFloat(280), Design.Settings.windowWidth] {
            window.setContentSize(NSSize(width: width, height: 560))
            root.layoutSubtreeIfNeeded()
            pumpRunLoop(0.08)
        }

        state.model = "gpt-4.1-mini"
        state.timeout = 60
        root.layoutSubtreeIfNeeded()
        pumpRunLoop()

        let buttons = descendants(root).compactMap { $0 as? NSPopUpButton }
        XCTAssertGreaterThanOrEqual(buttons.count, 2)
    }
}

@MainActor
private final class HistoryPaneReproState: ObservableObject {
    @Published var isEnabled = true
    @Published var retention: HistoryRetention = .fiveHundred
}

private struct HistoryPaneReproFixture: View {
    @ObservedObject var state: HistoryPaneReproState

    var body: some View {
        SettingsForm {
            SettingsGroup {
                SettingsToggleRow(L10n.text("saveHistory"), isOn: $state.isEnabled)
                SettingsFixedPickerRow(
                    title: L10n.text("history.retention"),
                    selection: $state.retention,
                    options: HistoryRetention.allCases.map { ($0, $0.title) }
                )
                SettingsButtonRow(L10n.text("history.title")) {
                    Button(L10n.text("open")) {}
                }
            }
        }
    }
}

@MainActor
private final class ServicePageReproState: ObservableObject {
    @Published var model = "provider/very-long-multimodal-reasoning-model-2026-preview-edition"
    @Published var manual = ["custom-model"]
    @Published var timeout = 30
    @Published var style = "openai"
}

private struct ServicePageReproFixture: View {
    @ObservedObject var state: ServicePageReproState

    var body: some View {
        SettingsServicePage(explanation: L10n.text("enabledServicesAppearInResultsDragTo")) {
            VStack { Text("OpenAI") }
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: Design.Space.m) {
                    SettingsModelRow(
                        text: $state.model,
                        models: [state.model, "gpt-4.1-mini"],
                        manualModels: $state.manual,
                        isLoading: false,
                        fetch: {}
                    )
                    SettingsFixedPickerRow(
                        title: L10n.text("apiFormat"),
                        selection: $state.style,
                        options: [("openai", "OpenAI"), ("anthropic", "Anthropic")]
                    )
                    SettingsFixedPickerRow(
                        title: L10n.text("timeout"),
                        selection: $state.timeout,
                        options: [15, 30, 60, 120].map { ($0, "\($0)s") }
                    )
                }
                .padding(Design.Space.m)
            }
        } footer: {
            EmptyView()
        }
    }
}
