import AppKit

extension TranslationModel {
    // MARK: Service List & Expansion State

    func isServiceExpanded(_ provider: TranslationProviderID) -> Bool {
        expandedProviders.contains(provider)
    }

    func serviceCardMode(_ provider: TranslationProviderID) -> ServiceCardMode {
        serviceCardModes[provider] ?? settings.serviceCardMode(provider)
    }

    func shouldAutoTranslate(_ provider: TranslationProviderID) -> Bool {
        switch serviceCardMode(provider) {
        case .normal: return true
        case .rememberFold: return isServiceExpanded(provider)
        case .alwaysFold: return false
        }
    }

    func setServiceCardMode(_ provider: TranslationProviderID, mode: ServiceCardMode) {
        let changed = serviceCardMode(provider) != mode
        serviceCardModes[provider] = mode
        settings.setServiceCardMode(mode, provider: provider)
        switch mode {
        case .normal:
            // Clear any legacy collapsed flag so restarts remain consistent while keeping the current round's state untouched.
            settings.setServiceExpanded(true, provider: provider)
        case .rememberFold:
            settings.setServiceExpanded(isServiceExpanded(provider), provider: provider)
        case .alwaysFold:
            if expandedProviders.remove(provider) != nil, speech.isActive(.result(of: provider)) {
                speech.stop()
            }
        }
        if !changed { objectWillChange.send() }
    }

    internal func applyCardModesForNewRound() {
        for item in serviceInstances {
            switch serviceCardMode(item.id) {
            case .normal:
                expandedProviders.insert(item.id)
            case .rememberFold:
                break
            case .alwaysFold:
                if expandedProviders.remove(item.id) != nil, speech.isActive(.result(of: item.id)) {
                    speech.stop()
                }
            }
        }
    }

    internal func collapseAlwaysFoldServices() {
        for item in serviceInstances where serviceCardMode(item.id) == .alwaysFold {
            if expandedProviders.remove(item.id) != nil, speech.isActive(.result(of: item.id)) {
                speech.stop()
            }
        }
    }

    func refreshServicePresentation() {
        let presentation = Dictionary(uniqueKeysWithValues: visibleServices().map { ($0.id, $0) })
        serviceResults = serviceResults.map { result in
            guard let labels = presentation[result.id] else { return result }
            var result = result
            result.title = labels.title
            result.subtitle = labels.subtitle
            if result.id == .ecdict, let entry = result.dictionaryEntry {
                result.text = entry.formattedText
            }
            return result
        }
    }

    var displayedServiceResults: [TranslationServiceResult] {
        guard serviceResults.isEmpty else { return serviceResults }
        return visibleServices()
    }

    /// Services included in the results list under current settings, in display order, as idle placeholder results.
    /// Filters by enabled state and dictionary/Apple availability without validating BYOK configuration; config errors are surfaced during requests.
    /// Apple Translation is unavailable while the panel is closed; `keepingAppleResult` keeps its slot so an existing result is not dropped.
    internal func visibleServices(keepingAppleResult: Bool = false) -> [TranslationServiceResult] {
        serviceInstances.compactMap { item in
            guard item.enabled else { return nil }
            if item.provider == .dictionary, !dictionaryService.isAvailable { return nil }
            if item.provider == .apple, !systemTranslationBridgeAvailable, !keepingAppleResult { return nil }
            return servicePlaceholder(id: item.id, title: item.displayName, subtitle: item.provider.isBuiltIn ? "" : item.configuration.hostLabel, isTranslation: item.provider != .dictionary)
        }
    }

    /// Syncs the displayed results list after enabling, disabling, or renaming services in Settings:
    /// removes disabled services and cancels their requests; adds newly enabled ones and queries only them if source text exists; leaves others unchanged.
    /// When no results exist yet, the list is generated live from settings by `displayedServiceResults`, so nothing needs updating.
    internal func serviceListDidChange(requestAddedServices: Bool = true) {
        guard !serviceResults.isEmpty else { return }
        let wanted = visibleServices(keepingAppleResult: hasCurrentResult(.appleTranslation))
        let wantedIDs = Set(wanted.map(\.id))
        for removed in serviceResults where !wantedIDs.contains(removed.id) {
            serviceTasks[removed.id]?.cancel()
            serviceTasks[removed.id] = nil
            if removed.id == .appleTranslation { appleTranslationRequest = nil }
            if primaryResultID == removed.id { primaryResultID = nil }
            retryAfterDetection.removeAll { $0 == removed.id }
        }
        let existing = Dictionary(uniqueKeysWithValues: serviceResults.map { ($0.id, $0) })
        let added = wanted.filter { existing[$0.id] == nil }.map(\.id)
        serviceResults = wanted.map { placeholder in
            guard var current = existing[placeholder.id] else { return placeholder }
            // Keep existing results and update only the title (e.g., when a BYOK service is renamed).
            current.title = placeholder.title
            current.subtitle = placeholder.subtitle
            return current
        }
        if requestAddedServices && hasInputText {
            for provider in added {
                // Keep paused cards collapsed without sending requests (which may consume paid quota), matching normal translation behavior.
                if shouldAutoTranslate(provider) {
                    expandedProviders.insert(provider)
                    retryResult(provider)
                } else if let index = resultIndex(provider) {
                    expandedProviders.remove(provider)
                    serviceResults[index].phase = .skipped
                    serviceResults[index].issue = Self.pausedServiceIssue
                }
            }
        }
        if let generation { refreshOverallState(generation: generation) }
    }

    func hasCurrentResult(_ provider: TranslationProviderID) -> Bool {
        serviceResults.contains { $0.id == provider }
    }

    func setServiceExpanded(_ provider: TranslationProviderID, expanded: Bool) {
        if expanded != isServiceExpanded(provider) {
            if expanded {
                expandedProviders.insert(provider)
            } else {
                expandedProviders.remove(provider)
                // Collapsing a card hides its speech button, so stop any active speech playback as well.
                if speech.isActive(.result(of: provider)) { speech.stop() }
            }
            if serviceCardMode(provider) == .rememberFold {
                settings.setServiceExpanded(expanded, provider: provider)
            }
        }

        guard expanded else { return }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if !hasCurrentResult(provider) {
            let placeholders = displayedServiceResults
            guard placeholders.contains(where: { $0.id == provider }) else { return }
            serviceResults = placeholders
        }
        guard let result = serviceResults.first(where: { $0.id == provider }) else { return }
        guard result.phase == .idle || result.phase == .skipped || result.phase == .cancelled else { return }
        retryResult(provider)
    }

    private func servicePlaceholder(
        id: TranslationProviderID,
        title: String,
        subtitle: String = "",
        isTranslation: Bool
    ) -> TranslationServiceResult {
        .init(
            id: id,
            title: title,
            subtitle: subtitle,
            isTranslation: isTranslation,
            phase: .idle,
            text: "",
            dictionaryEntry: nil,
            errorMessage: nil
        )
    }

    func setSystemTranslationBridgeAvailable(_ available: Bool) {
        guard available != systemTranslationBridgeAvailable else { return }
        systemTranslationBridgeAvailable = available
        objectWillChange.send()
    }

    func refreshDictionaryAvailability() {
        objectWillChange.send()
        serviceListDidChange()
    }
}
