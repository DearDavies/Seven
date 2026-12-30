import AppKit

extension TranslationModel {
    // MARK: Input Preparation & UI Actions

    private static var supportsAppleTranslationOnOS: Bool {
        if #available(macOS 15.0, *) { return true }
        return false
    }

    func isEligibleForInputReplacement(_ item: ServiceInstance) -> Bool {
        item.enabled
            && item.provider != .dictionary
            && (item.provider != .apple || Self.supportsAppleTranslationOnOS)
    }

    /// Enabled text services eligible for explicit in-place replacement selection, in configured service order.
    var inputReplacementServiceCandidates: [ServiceInstance] {
        serviceInstances.filter(isEligibleForInputReplacement)
    }

    func setInputReplacementService(_ provider: TranslationProviderID?) {
        guard inputReplacementService != provider else { return }
        inputReplacementService = provider
        settings.inputReplacementService = provider
    }

    /// An isolated in-place replacement session queries a single enabled text service without modifying service toggles or card fold states.
    /// Explicit selection also allows custom-prompt services; "Use First Service in List" stays limited to translation-mode services.
    func beginInputReplacement(_ text: String) throws -> TranslationProviderID {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw InputReplacementError.empty }
        guard text.count <= 20_000 else { throw InputReplacementError.tooLong }
        prepareSelectedText(text)
        let available = visibleServices()
        let placeholder: TranslationServiceResult
        if let selectedID = inputReplacementService {
            guard let found = available.first(where: { $0.id == selectedID && $0.isTranslation }) else {
                throw InputReplacementError.selectedServiceUnavailable
            }
            placeholder = found
        } else {
            guard let first = available.first(where: { $0.isTranslation && instance($0.id)?.mode == .translate }) else {
                throw InputReplacementError.noService
            }
            placeholder = first
        }
        serviceResults = [placeholder]
        retryResult(placeholder.id)
        return placeholder.id
    }

    /// Returns whether content was actually copied so the button can show confirmation feedback.
    @discardableResult
    func copyResult(_ provider: TranslationProviderID) -> Bool {
        guard let value = serviceResults.first(where: { $0.id == provider })?.text, !value.isEmpty else { return false }
        NSPasteboard.general.clearForOwnWrite()
        NSPasteboard.general.setString(value, forType: .string)
        status = "结果已复制"
        return true
    }

    func editOccurred() {
        dismissScreenshotRecognition()
        speech.stop()
        cancel()
        collapseAlwaysFoldServices()
        historyRound = nil
        serviceResults = []
        issue = nil
        recoveryAction = nil
        resolvedTarget = nil
        status = "准备好，开始一段翻译。"
    }

    func updateInput(_ value: String) {
        guard value != input else { return }
        input = value
        editOccurred()
    }

    func beginClearTransition() {
        dismissScreenshotRecognition()
        speech.stop()
        cancel()
        collapseAlwaysFoldServices()
        input = ""
        historyRound = nil
        issue = nil
        recoveryAction = nil
        resolvedTarget = nil
        status = "准备好，开始一段翻译。"
    }

    func finishClearTransition() {
        guard input.isEmpty else { return }
        serviceResults = []
    }

    func clear() {
        beginClearTransition()
        finishClearTransition()
    }

    func clearPanelContentIfEnabled() {
        if clearTranslationOnDismiss { clear() }
    }

    func translateTerm(_ value: String) {
        let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term.count <= 20_000 else { return }
        if term == input {
            editOccurred()
        } else {
            updateInput(term)
        }
        translate()
    }

    func prepareSelectedText(_ value: String) {
        endScreenshotRecognition()
        endHiddenExternalSession()
        speech.stop()
        cancel()
        collapseAlwaysFoldServices()
        input = value
        historyRound = nil
        serviceResults = []
        issue = nil
        recoveryAction = nil
        resolvedTarget = target == Self.automaticTarget
            ? LanguageRouting.resolvedTarget(for: value, source: effectiveSource(for: value), target: target, primary: primaryLanguage, secondary: secondaryLanguage)
            : target
        status = "已读取选中文字"
    }

    func presentSelectionError(_ error: SelectionReadError) {
        endScreenshotRecognition()
        endHiddenExternalSession()
        speech.stop()
        cancel()
        historyRound = nil
        serviceResults = []
        issue = .forError(error)
        recoveryAction = nil
        status = "划词翻译未完成"
    }

    /// Empties the panel for a framed screenshot whose text is still being recognized.
    func beginScreenshotRecognition() {
        prepareSelectedText("")
        resolvedTarget = nil
        isRecognizingScreenshot = true
        status = "正在识别文字…"
    }

    func endScreenshotRecognition() {
        if isRecognizingScreenshot { isRecognizingScreenshot = false }
    }

    private func dismissScreenshotRecognition() {
        guard isRecognizingScreenshot else { return }
        endScreenshotRecognition()
        onScreenshotRecognitionDismissed?()
    }

    func prepareScreenshotText(_ value: String, needsReview: Bool = false) {
        prepareSelectedText(value)
        status = needsReview
            ? "识别质量较低，请校对后按 Enter 翻译"
            : "已识别截图文字 · \(value.count) 字符"
    }

    func presentScreenshotError(_ error: ScreenshotTranslationError) {
        endScreenshotRecognition()
        endHiddenExternalSession()
        speech.stop()
        cancel()
        historyRound = nil
        serviceResults = []
        issue = .forError(error)
        recoveryAction = nil
        status = "截图翻译未完成"
    }

    var canRetryGlobalIssue: Bool {
        hasInputText && issue == Self.noServicesIssue
    }

    var recoveryTitle: String? {
        recoveryAction == .serviceSettings ? L10n.text("serviceSettings") : nil
    }

    func performRecovery() {
        if recoveryAction == .serviceSettings { openSettings() }
    }

    func hide() { dismissScreenshotRecognition(); speech.stop(); cancel(); onHide?() }
    func openSettings() { onOpenSettings?() }
    func openHistory() { onOpenHistory?() }
    func startScreenshot() { onStartScreenshot?() }

    var hasInputText: Bool { !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    @discardableResult
    func copyInput() -> Bool {
        guard !input.isEmpty else { return false }
        NSPasteboard.general.clearForOwnWrite()
        NSPasteboard.general.setString(input, forType: .string)
        status = "识别文字已复制"
        return true
    }
}
