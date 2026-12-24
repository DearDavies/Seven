import SwiftUI
import AppKit
import Carbon
import CoreGraphics

enum ShortcutCaptureAttempt:Equatable {
    case saved([String])
    case cleared
    case failed(String)
    case needsAccessibility(String)

    var isComplete: Bool {
        switch self {
        case .saved, .cleared: return true
        case .failed, .needsAccessibility: return false
        }
    }
}

/// Both recording modes share presentation and event monitoring, differing only in validation and save policies.
@MainActor enum ShortcutCaptureTarget {
    case combination(HotKeyManager)
    case tool(ScreenshotToolbarAction,ScreenshotToolbarPreferences)
    var currentKeys:[String] {
        switch self {
        case .combination(let manager):return manager.isEnabled ? manager.shortcut.keyLabels:[]
        case .tool(let action,let preferences):return [preferences.hint(action)]
        }
    }
    var isCombination:Bool {if case .combination=self {return true};return false}

    var allowsDoubleTap: Bool {
        guard case .combination(let manager) = self else { return false }
        return manager.allowsDoubleTap
    }

    var canClear: Bool {
        guard case .combination(let manager) = self else { return false }
        return manager.allowsUnset && manager.isEnabled
    }

    var canRestore: Bool {
        switch self {
        case .combination(let manager):
            guard let shortcut = manager.defaultShortcutForDisplay else { return false }
            return !manager.isEnabled || manager.shortcut != shortcut
        case .tool(let action, let preferences):
            return action.acceptsKey && preferences.item(action).key != action.defaultKey
        }
    }

    func restore() -> ShortcutCaptureAttempt {
        switch self {
        case .combination(let manager):
            if let issue = manager.reset() { return .failed(issue.text) }
        case .tool(let action, let preferences):
            guard preferences.resetKey(action) else {
                return .failed(L10n.text("anotherActionUsesTheDefaultKeyChange"))
            }
        }
        return .saved(currentKeys)
    }

    func record(_ event:NSEvent)->ShortcutCaptureAttempt {
        switch self {
        case .combination(let manager):
            if event.keyCode == UInt16(kVK_Delete), canClear,
               event.modifierFlags.intersection([.command, .option, .control, .shift, .function]).isEmpty {
                manager.clear()
                return .cleared
            }
            guard let shortcut=KeyboardShortcut(event:event) else{return .failed(L10n.text("includeOrAndTryADifferentShortcut"))}
            return manager.update(shortcut) ? .saved(shortcut.keyLabels):.failed(manager.statusMessage)
        case .tool(let action,let preferences):
            if let problem=preferences.recordingProblem(event,for:action) {return .failed(problem)}
            guard let key=event.charactersIgnoringModifiers?.lowercased(),preferences.setKey(key,for:action) else{return .failed(L10n.text("couldNotSaveThisShortcutTryAgain"))}
            return .saved([key.uppercased()])
        }
    }

    func recordDoubleTap(_ modifier: DoubleTapModifier) -> ShortcutCaptureAttempt {
        guard case .combination(let manager) = self, manager.allowsDoubleTap else {
            return .failed(L10n.text("includeOrAndTryADifferentShortcut"))
        }
        guard manager.hasAccessibilityPermission else {
            return .needsAccessibility(L10n.text("shortcut.doubleTapAccessibilityRequired"))
        }
        let shortcut = KeyboardShortcut.doubleTap(modifier)
        return manager.update(shortcut) ? .saved(shortcut.keyLabels) : .failed(manager.statusMessage)
    }
}

/// Gently shakes horizontally on failure.
private struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: Design.ShortcutRecorder.shakeDistance * sin(animatableData * .pi * 4), y: 0))
    }
}

/// Shortcut recorder: displays examples, live modifiers, and results as keycaps, validating inside the popover.
/// Suspends all global Seven shortcuts during recording so key presses reach this view.
struct ShortcutCaptureView: View {
    @ObservedObject private var interfaceLanguage = InterfaceLanguageState.shared
    @Environment(\.dismiss) private var dismiss
    let action: String
    let target:ShortcutCaptureTarget
    init(action:String,manager:HotKeyManager,allManagers:[HotKeyManager]) {
        self.action=action;target = .combination(manager);self.allManagers=allManagers
    }
    init(action:String,target:ShortcutCaptureTarget,allManagers:[HotKeyManager]) {
        self.action=action;self.target=target;self.allManagers=allManagers
    }
    /// All Seven shortcuts (including the one being recorded), suspended together during recording.
    let allManagers: [HotKeyManager]

    struct ShortcutExample: Equatable {
        let keys: [String]
        let labelKey: String
    }

    /// Tracks physical key presses whose keyDown never arrives within the grace interval.
    /// Waits for key release after any delivered keyDown so holding a conflicting key never overwrites the real error.
    struct InterceptedKeyDetector: Equatable {
        private var seenAt: ContinuousClock.Instant?
        private var lastKeyDownSequence: UInt64
        private var waitingForRelease = false
        private var wasKeyDown = false

        init(initialKeyDownSequence: UInt64 = 0) {
            self.lastKeyDownSequence = initialKeyDownSequence
        }

        mutating func poll(
            now: ContinuousClock.Instant,
            isKeyDown: Bool,
            keyDownSequence: UInt64,
            grace: Duration
        ) -> Bool {
            if keyDownSequence != lastKeyDownSequence {
                lastKeyDownSequence = keyDownSequence
                seenAt = nil
                waitingForRelease = true
                wasKeyDown = isKeyDown
                return false
            }
            if waitingForRelease {
                if !isKeyDown {
                    waitingForRelease = false
                    wasKeyDown = false
                }
                return false
            }
            if !wasKeyDown, isKeyDown {
                seenAt = now
            }
            wasKeyDown = isKeyDown
            if let seen = seenAt, seen.duration(to: now) >= grace {
                seenAt = nil
                return true
            }
            return false
        }
    }

    @State private var keyMonitor: Any?
    @State private var flagsMonitor: Any?
    @State private var interruptMonitor: Any?
    @State private var heldModifiers: [String] = []
    @State private var currentFlags: NSEvent.ModifierFlags = []
    @State private var doubleTapState = ModifierDoubleTapStateMachine()
    @State private var pendingDoubleTapModifier: DoubleTapModifier?
    @State private var pendingResetTask: Task<Void, Never>?
    @State private var result: ShortcutCaptureAttempt?
    @State private var closeTask:Task<Void,Never>?
    @State private var shakes: CGFloat = 0
    @State private var showsInterceptedHint = false
    @State private var interceptWatch: Task<Void, Never>?
    @State private var keyDownSequence: UInt64 = 0
    @State private var exampleIndex = 0
    @State private var exampleCycleTask: Task<Void, Never>?

    static let closeDelay = Design.Motion.settle
    /// If a regular key or function key is detected as pressed and no key event arrives within this interval, assume the system or another app intercepted it.
    static let interceptGrace: Duration = .milliseconds(200)
    static let exampleCycleInterval: Duration = .seconds(2)

    static func examples(isCombination: Bool, allowsDoubleTap: Bool) -> [ShortcutExample] {
        guard isCombination else { return [] }
        if allowsDoubleTap {
            return [
                ShortcutExample(keys: ["⌃", "⌥", "S"], labelKey: "shortcut.example.combination"),
                ShortcutExample(keys: ["F5"], labelKey: "shortcut.example.functionKey"),
                ShortcutExample(keys: ["⌘", "⌘"], labelKey: "shortcut.example.doubleTap")
            ]
        }
        return [
            ShortcutExample(keys: ["⌥", "W"], labelKey: "shortcut.example.combination"),
            ShortcutExample(keys: ["F5"], labelKey: "shortcut.example.functionKey")
        ]
    }

    private var examples: [ShortcutExample] {
        Self.examples(isCombination: target.isCombination, allowsDoubleTap: target.allowsDoubleTap)
    }

    private var showsExamples: Bool {
        !examples.isEmpty && result == nil && !showsInterceptedHint && heldModifiers.isEmpty && pendingDoubleTapModifier == nil
    }

    private var activeExample: ShortcutExample? {
        guard !examples.isEmpty else { return nil }
        return examples[exampleIndex % examples.count]
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: Design.Space.s) {
                if !examples.isEmpty {
                    Text(L10n.text("shortcut.example.prefix"))
                        .font(Design.Text.note.font)
                        .foregroundStyle(ThemeStyle.inkSecondary)
                        .opacity(showsExamples ? 1 : 0)
                        .accessibilityHidden(!showsExamples)
                }
                keycaps
                    .modifier(ShakeEffect(animatableData: shakes))
                    .frame(minHeight: Design.ShortcutRecorder.keycapsHeight)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(accessibilityText)
                Text(statusLine)
                    .id(showsExamples ? "example-\(exampleIndex)" : "status")
                    .transition(.opacity)
                    .font(Design.Text.note.font)
                    .foregroundStyle(statusIsError ? ThemeStyle.error : ThemeStyle.inkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if showsAccessibilityAction {
                    Button(L10n.text("grantAccess")) {
                        dismiss()
                        DispatchQueue.main.async {
                            PermissionGuide.shared.authorize(.accessibility) {
                                NotificationCenter.default.post(
                                    name: HotKeyManager.accessibilityPermissionDidChangeNotification,
                                    object: nil
                                )
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                } else if target.canRestore, result?.isComplete != true {
                    Button(L10n.text("restoreDefault")) { finish(target.restore()) }
                        .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, Design.Space.xl)
            .padding(.top, Design.Space.l)
            .padding(.bottom, Design.Space.m)
            ThemedDivider()
            HStack(spacing: Design.Space.s) {
                Text(action).font(Design.Text.bodyDigits.font).lineLimit(1)
                Spacer()
                if target.canClear, result?.isComplete != true {
                    keyHint("delete", key: "⌫")
                }
                keyHint("close", key: "Esc")
            }
            .padding(.horizontal, Design.Space.m)
            .padding(.vertical, Design.Space.s)
        }
        .frame(width: Design.ShortcutRecorder.width)
        .onAppear(perform: begin)
        .onDisappear(perform: end)
    }

    private func keyHint(_ titleKey: String, key: String) -> some View {
        HStack(spacing: Design.Space.xs) {
            Text(L10n.text(titleKey)).font(Design.Text.note.font).foregroundStyle(ThemeStyle.inkSecondary)
            Keycap(label: key, style: .normal, text: .note)
        }.fixedSize().accessibilityElement(children: .combine)
    }

    private var showsAccessibilityAction: Bool {
        if case .needsAccessibility = result { return true }
        return false
    }

    @ViewBuilder
    private var keycaps: some View {
        switch result {
        case .saved(let keys):
            KeycapRow(keys: keys, style: .accent, text: .content)
        case .cleared, .failed, .needsAccessibility, nil:
            if !heldModifiers.isEmpty {
                HStack(spacing: Design.Keycap.spacing) {
                    KeycapRow(keys: heldModifiers, style: .normal, text: .content)
                    Keycap(label: "", style: .empty, text: .content)
                }
            } else if let pending = pendingDoubleTapModifier {
                HStack(spacing: Design.Keycap.spacing) {
                    KeycapRow(keys: [pending.symbol], style: .normal, text: .content)
                    Keycap(label: "", style: .empty, text: .content)
                }
            } else if showsExamples, let example = activeExample {
                KeycapRow(keys: example.keys, style: .placeholder, text: .content)
                    .id(exampleIndex)
                    .transition(.opacity)
            } else {
                HStack(spacing: Design.Space.s) {
                    Text(L10n.text("current")).font(Design.Text.body.font).foregroundStyle(ThemeStyle.inkSecondary)
                    KeycapRow(keys: target.currentKeys.isEmpty ? [L10n.text("notSet")]:target.currentKeys, style: .placeholder, text: .content)
                }
            }
        }
    }

    private var statusLine: String {
        if showsInterceptedHint, result?.isComplete != true {
            return L10n.text("anotherAppInterceptedThatShortcutTryA")
        }
        switch result {
        case .saved: return L10n.text("saved")
        case .cleared: return L10n.text("notSet")
        case .failed(let message), .needsAccessibility(let message): return message
        case nil:
            if showsExamples, let example = activeExample {
                return L10n.text(example.labelKey)
            }
            return target.isCombination ? L10n.text("pressAShortcutContainingOr") : L10n.text("press09OrAZOr")
        }
    }

    private var statusIsError: Bool {
        switch result {
        case .failed, .needsAccessibility: return true
        case .saved, .cleared, nil: return false
        }
    }

    private var accessibilityText: String {
        switch result {
        case .saved(let keys): return L10n.format("setTo", String(describing: keys.joined()))
        case .cleared: return L10n.text("notSet")
        case .failed(let message), .needsAccessibility(let message): return message
        case nil:
            if !heldModifiers.isEmpty {
                return L10n.format("holding", String(describing: heldModifiers.joined()))
            }
            if let pending = pendingDoubleTapModifier {
                return L10n.format("holding", pending.symbol)
            }
            return L10n.format("waitingForAShortcutCurrentShortcut", String(describing: target.currentKeys.joined()))
        }
    }

    private func fail(_ attempt: ShortcutCaptureAttempt) {
        result = attempt
        NSSound.beep()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        withAnimation(.linear(duration: Design.Motion.standard)) { shakes += 1 }
    }

    private func finish(_ attempt: ShortcutCaptureAttempt) {
        clearPendingDoubleTap()
        switch attempt {
        case .cleared:
            interceptWatch?.cancel()
            interceptWatch = nil
            result = attempt
            dismiss()
        case .saved:
            interceptWatch?.cancel()
            interceptWatch = nil
            result = attempt
            closeTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.closeDelay))
                if !Task.isCancelled { dismiss() }
            }
        case .failed, .needsAccessibility:
            fail(attempt)
        }
    }

    private func clearPendingDoubleTap() {
        pendingResetTask?.cancel()
        pendingResetTask = nil
        pendingDoubleTapModifier = nil
        doubleTapState.reset()
    }

    private func begin() {
        allManagers.forEach { $0.suspend() }
        if target.isCombination, interceptWatch == nil {
            interceptWatch = Task { @MainActor in await watchForInterceptedKey() }
        }
        if examples.count > 1, exampleCycleTask == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            exampleCycleTask = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.exampleCycleInterval)
                    guard !Task.isCancelled else { break }
                    if showsExamples {
                        withAnimation(.easeInOut(duration: Design.Motion.standard)) {
                            exampleIndex = (exampleIndex + 1) % examples.count
                        }
                    }
                }
            }
        }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            if result?.isComplete == true { return event }
            let wasHolding = !heldModifiers.isEmpty
            currentFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            heldModifiers = Self.modifierKeys(for: event.modifierFlags)
            if !wasHolding, !heldModifiers.isEmpty {
                // Start a fresh attempt: clear the previous result and hint.
                result = nil
                showsInterceptedHint = false
            }
            if target.allowsDoubleTap {
                let outcome = doubleTapState.handleFlagsChanged(
                    keyCode: event.keyCode,
                    rawFlags: event.modifierFlags.rawValue,
                    modifierFlags: event.modifierFlags,
                    timestamp: event.timestamp,
                    keyDownCounter: CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown),
                    mouseButtonsDown: NSEvent.pressedMouseButtons != 0,
                    isSecureInput: false
                )
                switch outcome {
                case .awaitingSecond(let modifier):
                    pendingDoubleTapModifier = modifier
                    pendingResetTask?.cancel()
                    let delay = doubleTapState.maxGapInterval
                    pendingResetTask = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(delay))
                        if !Task.isCancelled {
                            pendingDoubleTapModifier = nil
                            doubleTapState.reset()
                        }
                    }
                case .secondPressed(let modifier):
                    // Cancel the gap timeout once the second press begins; excessive hold is rejected on release.
                    pendingResetTask?.cancel()
                    pendingResetTask = nil
                    pendingDoubleTapModifier = modifier
                case .triggered(let modifier):
                    pendingResetTask?.cancel()
                    pendingResetTask = nil
                    pendingDoubleTapModifier = nil
                    finish(target.recordDoubleTap(modifier))
                case .none:
                    if doubleTapState.pendingModifier == nil {
                        pendingResetTask?.cancel()
                        pendingResetTask = nil
                        pendingDoubleTapModifier = nil
                    }
                }
            }
            return event
        }
        if target.allowsDoubleTap {
            let interruptMask: NSEvent.EventTypeMask = [
                .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .systemDefined
            ]
            interruptMonitor = NSEvent.addLocalMonitorForEvents(matching: interruptMask) { event in
                if SelectionReader.isSynthetic(event) { return event }
                if event.type == .scrollWheel, !event.momentumPhase.isEmpty { return event }
                clearPendingDoubleTap()
                return event
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if result?.isComplete == true { return nil }
            // Ignore key events simulated by Seven itself (such as ⌘C during text selection) so only real user keystrokes are recorded.
            if SelectionReader.isSynthetic(event) { return nil }
            keyDownSequence &+= 1
            clearPendingDoubleTap()
            if event.keyCode == UInt16(kVK_Escape) { dismiss(); return nil }
            showsInterceptedHint = false
            finish(target.record(event))
            return nil
        }
    }

    private func end() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        if let interruptMonitor { NSEvent.removeMonitor(interruptMonitor) }
        keyMonitor = nil
        flagsMonitor = nil
        interruptMonitor = nil
        closeTask?.cancel();closeTask=nil
        exampleCycleTask?.cancel()
        exampleCycleTask = nil
        clearPendingDoubleTap()
        interceptWatch?.cancel()
        interceptWatch = nil
        allManagers.forEach { $0.resume() }
    }

    /// Watches for physically pressed keys whose keyDown never arrives within 200 ms (intercepted by the system or another app).
    /// Covers any non-modifier key while ⌘/⌥/⌃ is held, and F1-F12 even without primary modifiers.
    @MainActor
    private func watchForInterceptedKey() async {
        var detector = InterceptedKeyDetector(initialKeyDownSequence: keyDownSequence)
        while !Task.isCancelled {
            let hasPrimary = !currentFlags.intersection([.command, .option, .control]).isEmpty
            let isDown = hasPrimary ? Self.isNonModifierKeyDown() : Self.isFunctionKeyDown()
            if detector.poll(
                now: ContinuousClock.now,
                isKeyDown: isDown,
                keyDownSequence: keyDownSequence,
                grace: Self.interceptGrace
            ) {
                if result?.isComplete != true {
                    result = nil
                    showsInterceptedHint = true
                }
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    /// Virtual key codes for modifier keys (including Fn and Caps Lock), excluded when detecting regular key presses.
    private static let modifierKeyCodes: Set<CGKeyCode> = Set([
        kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift, kVK_Option, kVK_RightOption,
        kVK_Control, kVK_RightControl, kVK_CapsLock, kVK_Function
    ].map { CGKeyCode($0) })

    private static let functionKeyCodes: [CGKeyCode] = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
        kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12
    ].map { CGKeyCode($0) }

    static func isNonModifierKeyDown() -> Bool {
        (0..<128).contains { code in
            let key = CGKeyCode(code)
            return !modifierKeyCodes.contains(key) && CGEventSource.keyState(.hidSystemState, key: key)
        }
    }

    static func isFunctionKeyDown() -> Bool {
        functionKeyCodes.contains { CGEventSource.keyState(.hidSystemState, key: $0) }
    }

    static func modifierKeys(for flags: NSEvent.ModifierFlags) -> [String] {
        let flags = flags.intersection(.deviceIndependentFlagsMask)
        var keys: [String] = []
        if flags.contains(.control) { keys.append("⌃") }
        if flags.contains(.option) { keys.append("⌥") }
        if flags.contains(.shift) { keys.append("⇧") }
        if flags.contains(.command) { keys.append("⌘") }
        return keys
    }
}
