import Foundation

/// Central allowlist of portable preferences; machine-local paths, window frames, onboarding, and diagnostics are excluded.
@MainActor
enum ConfigurationSettingRegistry {
    enum ValueKind {
        case bool
        case int
        case double
        case string
        case stringArray
        case shortcut(allowsDoubleTap: Bool)
        case toolbarItems
        case toolOptions
    }

    struct Descriptor {
        let key: String
        let kind: ValueKind
        let validate: (ConfigurationSettingValue) -> ConfigurationSettingValue?

        init(
            key: String,
            kind: ValueKind,
            validate: @escaping (ConfigurationSettingValue) -> ConfigurationSettingValue? = { $0 }
        ) {
            self.key = key
            self.kind = kind
            self.validate = validate
        }
    }

    /// Explicitly excluded machine-local keys guarded by unit tests so they never leak into exports.
    static let excludedMachineLocalKeys: Set<String> = [
        "screenshotPreviousArea.v1",
        "screenshotSave.folder.v1",
        "recording.saveFolder.v1",
        "screenRecording.microphoneDeviceID.v1",
        "onboarding.v1",
        "diagnostics.previousLaunch.v1",
        "diagnostics.crashReportingEnabled.v1",
        "diagnostics.crashConsentGeneration.v1",
        "diagnostics.retiredCrashGenerations.v1",
        "screenshotScrollDiagnostics.v1",
        "ocr.preparedBuild.v1",
        "ocr.showOriginal.v1",
        "ocr.splitRatio.v1",
        "ocr.windowFrame.v1",
        "ocr.windowFrame.text.v1",
        "ocr.windowFrame.comparison.v1",
        "screenshotShelf.order.v1",
        "screenshotShelf.retainedCount.v1",
        "screenshotShelf.recordingBytes.v1",
        "serviceConfiguration.v1",
        "configured",
        "appleTranslationEnabled",
        "ecdictEnabled",
        "youdaoEnabled",
        "googleEnabled",
        "customServiceEnabled",
        "ocr.fontSize.v1",
        "updates.automatic.v1",
        "capture.separatePreferences.v1",
        ScreenshotToolPreferences.spotlightOpacityUpdatedKey
    ]

    static let spotlightKey = "screenshotToolOptions.v1.\(ScreenshotEditorTool.highlight.rawValue)"

    static let shortcutDescriptors: [Descriptor] = {
        let globalKeys = [
            "selectionHotKey.v1",
            "inputHotKey.v1",
            "replacementHotKey.v1",
            "screenshotHotKey.v1",
            "imageTranslation.hotKey.v1",
            "history.openHotKey.v1",
            HotKeyManager.regionCaptureStorageKey,
            "fullCaptureHotKey.v1",
            "previousCaptureHotKey.v1",
            "scrollCaptureHotKey.v1",
            "screenRecordingHotKey.v1",
            "openImageHotKey.v1",
            "openClipboardImageHotKey.v1",
            "pinVisibilityHotKey.v1",
            "clipboardPinHotKey.v1",
            "pinCloseAllHotKey.v1",
            OCRShortcuts.captureStorageKey,
            "ocr.silentCaptureHotKey.v1",
            "ocr.openWindowHotKey.v1",
            "ocr.clipboardHotKey.v1",
            "ocr.fileHotKey.v1",
            "screenshotShelf.hotKey.v1"
        ]
        let localKeys = [
            "pinCloseHotKey.v1"
        ]
        let globals = globalKeys.map { key in
            Descriptor(key: key, kind: .shortcut(allowsDoubleTap: true)) { value in
                validateShortcut(value, allowsDoubleTap: true)
            }
        }
        let locals = localKeys.map { key in
            Descriptor(key: key, kind: .shortcut(allowsDoubleTap: false)) { value in
                validateShortcut(value, allowsDoubleTap: false)
            }
        }
        return globals + locals
    }()

    static let descriptors: [Descriptor] = {
        var list: [Descriptor] = [
            // General, appearance, and updates
            Descriptor(key: InterfaceLanguage.preferenceKey, kind: .string) { value in
                guard case .string(let raw) = value, InterfaceLanguage(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: SettingsStore.menuBarIconVisibilityKey, kind: .bool),
            Descriptor(key: MenuBarIcon.storageKey, kind: .string) { value in
                guard case .string(let raw) = value, MenuBarIcon(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: StatusMenuPreferences.key, kind: .string) { value in
                guard case .string(let raw) = value else { return nil }
                return .string(StatusMenuPreferences(rawValue: raw).rawValue)
            },
            Descriptor(key: AppearanceMode.storageKey, kind: .string) { value in
                guard case .string(let raw) = value, AppearanceMode(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: ThemeManager.lightThemeKey, kind: .string) { value in
                guard case .string(let raw) = value,
                      ThemePreset.choices(for: .light).contains(where: { $0.id == raw }) else { return nil }
                return .string(raw)
            },
            Descriptor(key: ThemeManager.darkThemeKey, kind: .string) { value in
                guard case .string(let raw) = value,
                      ThemePreset.choices(for: .dark).contains(where: { $0.id == raw }) else { return nil }
                return .string(raw)
            },
            Descriptor(key: ContentFontSize.preferenceKey, kind: .double) { value in
                guard let number = numericDouble(value), number.isFinite, ContentFontSize.range.contains(number) else { return nil }
                return .double(number)
            },
            Descriptor(key: AppUpdater.automaticDownloadsKey, kind: .bool),

            // Translation, language routing, panel layout, history settings, speech, and selection bubble
            Descriptor(key: "primaryLanguage", kind: .string) { value in
                guard case .string(let raw) = value else { return nil }
                let migrated = LanguageCatalog.migrate(raw)
                return LanguageCatalog.language(migrated) != nil ? .string(migrated) : nil
            },
            Descriptor(key: "secondaryLanguage", kind: .string) { value in
                guard case .string(let raw) = value else { return nil }
                let migrated = LanguageCatalog.migrate(raw)
                return LanguageCatalog.language(migrated) != nil ? .string(migrated) : nil
            },
            Descriptor(key: "sourceLanguage.v1", kind: .string) { value in
                guard case .string(let raw) = value,
                      raw == LanguageCatalog.automatic || LanguageCatalog.language(raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: "targetLanguage.v1", kind: .string) { value in
                guard case .string(let raw) = value,
                      raw == LanguageCatalog.automatic || LanguageCatalog.language(raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: LanguageDetectionMode.storageKey, kind: .string) { value in
                guard case .string(let raw) = value, LanguageDetectionMode(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: "commonLanguages.v1", kind: .stringArray) { value in
                guard case .stringArray(let codes) = value else { return nil }
                let valid = codes.reduce(into: [String]()) { result, code in
                    if LanguageCatalog.language(code) != nil, !result.contains(code) { result.append(code) }
                }
                return valid.isEmpty ? nil : .stringArray(valid)
            },
            Descriptor(key: PanelPlacementMode.storageKey, kind: .string) { value in
                guard case .string(let raw) = value, PanelPlacementMode(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: "pinned", kind: .bool),
            Descriptor(key: "clearTranslationOnDismiss.v1", kind: .bool),
            Descriptor(key: "rendersCustomResultsAsMarkdown.v1", kind: .bool),
            Descriptor(key: "inputMaximumHeight.v2", kind: .int) { value in
                guard let number = numericInt(value) else { return nil }
                let normalized = TranslationWindowLayoutPreferences.normalizedInputMaximumHeight(number)
                return normalized == number ? .int(number) : nil
            },
            Descriptor(key: "maximumWindowHeightRatio.v3", kind: .double) { value in
                guard let number = numericDouble(value), number.isFinite else { return nil }
                let normalized = TranslationWindowLayoutPreferences.normalizedMaximumWindowHeightRatio(number)
                return abs(normalized - number) < 0.0001 ? .double(normalized) : nil
            },
            Descriptor(key: "inputReplacementService.v1", kind: .string) { value in
                guard case .string(let raw) = value, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return .string(raw)
            },
            Descriptor(key: "youdaoShowsPronunciations", kind: .bool),
            Descriptor(key: "youdaoShowsDefinitions", kind: .bool),
            Descriptor(key: "youdaoShowsPhrases", kind: .bool),
            Descriptor(key: "youdaoShowsExamples", kind: .bool),
            Descriptor(key: "historyEnabled", kind: .bool),
            Descriptor(key: HistoryStore.retentionKey, kind: .int) { value in
                guard let number = numericInt(value), HistoryRetention(rawValue: number) != nil else { return nil }
                return .int(number)
            },
            Descriptor(key: "speechEngine.v1", kind: .string) { value in
                guard case .string(let raw) = value, SpeechEngineID(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: SelectionBubblePreferences.enabledKey, kind: .bool),
            Descriptor(key: SelectionBubblePreferences.triggerModeKey, kind: .string) { value in
                guard case .string(let raw) = value, SelectionBubbleTriggerMode(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: SelectionBubblePreferences.clipboardFallbackKey, kind: .bool),
            Descriptor(key: SelectionBubblePreferences.excludedBundleIDsKey, kind: .stringArray) { validateStringList($0) },
            Descriptor(key: SelectionBubblePreferences.allowedSensitiveAppsKey, kind: .stringArray) { validateStringList($0) },

            // Screenshot, toolbar, shadow, pin, delivery, recording, OCR, and shelf
            Descriptor(key: ScreenshotCapturePreferences.completionSoundKey, kind: .bool),
            Descriptor(key: ScreenshotCapturePreferences.crosshairKey, kind: .bool),
            Descriptor(key: ScreenshotCapturePreferences.magnifierKey, kind: .bool),
            Descriptor(key: ScreenshotCapturePreferences.doubleClickKey, kind: .string) { value in
                guard case .string(let raw) = value, ScreenshotDoubleClickAction(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: ScreenshotSavePreferences.locationKey, kind: .string) { value in
                guard case .string(let raw) = value, ScreenshotSaveLocation(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: ScreenshotSavePreferences.formatKey, kind: .string) { value in
                guard case .string(let raw) = value, ScreenshotSaveFormat(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: "screenshotToolbar.v1", kind: .toolbarItems) { validateToolbarItems($0) },
            Descriptor(key: ScreenshotShadowPreferences.captureEnabled, kind: .bool),
            Descriptor(key: ScreenshotShadowPreferences.captureOpacity, kind: .double) { validateUnitDouble($0) },
            Descriptor(key: ScreenshotShadowPreferences.captureColor, kind: .string) { validateHexColor($0) },
            Descriptor(key: ScreenshotShadowPreferences.pinEnabled, kind: .bool),
            Descriptor(key: ScreenshotShadowPreferences.pinOpacity, kind: .double) { validateUnitDouble($0) },
            Descriptor(key: ScreenshotShadowPreferences.pinColor, kind: .string) { validateHexColor($0) },
            Descriptor(key: "screenshotOutputCornerRadius.v1", kind: .double) { value in
                guard let number = numericDouble(value), number.isFinite, (0...128).contains(number) else { return nil }
                return .double(number)
            },
            Descriptor(key: "screenshotTranslationService.v1", kind: .string) { value in
                guard case .string(let raw) = value, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return .string(raw)
            },
            Descriptor(key: ScreenshotPinPreferences.zoomKey, kind: .string) { value in
                guard case .string(let raw) = value, ScreenshotPinWheel(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: ScreenshotPinPreferences.opacityWheelKey, kind: .string) { value in
                guard case .string(let raw) = value, ScreenshotPinWheel(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: ScreenshotPinPreferences.textSelectionKey, kind: .bool),
            Descriptor(key: ScreenshotDeliveryPreferences.enabledKey, kind: .bool),
            Descriptor(key: ScreenshotDeliveryPreferences.storageKey, kind: .stringArray) { validateStringList($0) },
            Descriptor(key: RecordingOutputPreferences.locationKey, kind: .string) { value in
                guard case .string(let raw) = value, ScreenshotSaveLocation(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: RecordingOutputPreferences.soundKey, kind: .bool),
            Descriptor(key: ScreenRecordingPreferences.countdownKey, kind: .bool),
            Descriptor(key: ScreenRecordingPreferences.countdownSecondsKey, kind: .int) { value in
                guard let number = numericInt(value), ScreenRecordingCountdownDuration(rawValue: number) != nil else { return nil }
                return .int(number)
            },
            Descriptor(key: ScreenRecordingPreferences.selectedFormatKey, kind: .string) { value in
                guard case .string(let raw) = value, ScreenRecordingExportFormat(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: ScreenRecordingPreferences.gifQualityKey, kind: .string) { value in
                guard case .string(let raw) = value, ScreenRecordingGIFQuality(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: ScreenRecordingPreferences.mp4QualityKey, kind: .string) { value in
                guard case .string(let raw) = value, ScreenRecordingMP4Quality(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: ScreenRecordingPreferences.frameRateKey, kind: .int) { value in
                guard let number = numericInt(value), ScreenRecordingFrameRate(rawValue: number) != nil else { return nil }
                return .int(number)
            },
            Descriptor(key: ScreenRecordingPreferences.showsCursorKey, kind: .bool),
            Descriptor(key: ScreenRecordingPreferences.showsClickRippleKey, kind: .bool),
            Descriptor(key: ScreenRecordingPreferences.showsKeystrokesKey, kind: .bool),
            Descriptor(key: OCRRecognitionLanguages.preferenceKey, kind: .string) { value in
                guard case .string(let raw) = value, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return .string(raw)
            },
            Descriptor(key: OCRResultLayout.preferenceKey, kind: .string) { value in
                guard case .string(let raw) = value, OCRResultLayout(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: OCRMode.silentCompletionSoundKey, kind: .bool),
            Descriptor(key: OCRPreferences.recognizeQR.rawValue, kind: .bool),
            Descriptor(key: OCRPreferences.autoCopyResult.rawValue, kind: .bool),
            Descriptor(key: OCRPreferences.selectOriginalText.rawValue, kind: .bool),
            Descriptor(key: "screenshotShelf.enabled.v1", kind: .bool),
            Descriptor(key: "screenshotShelf.position.v1", kind: .string) { value in
                guard case .string(let raw) = value, ScreenshotShelfPosition(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: "screenshotShelf.clotheslinePosition.v1", kind: .string) { value in
                guard case .string(let raw) = value, ScreenshotShelfPosition(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: "screenshotShelf.style.v1", kind: .string) { value in
                guard case .string(let raw) = value, ScreenshotShelfStyle(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: "screenshotShelf.bar.v1", kind: .string) { value in
                guard case .string(let raw) = value, ScreenshotShelfBar(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: "screenshotShelf.click.v1", kind: .string) { value in
                guard case .string(let raw) = value, ScreenshotShelfClick(rawValue: raw) != nil else { return nil }
                return .string(raw)
            },
            Descriptor(key: "screenshotShelf.clotheslineTagPosition.v1", kind: .double) { validateUnitDouble($0) },
            Descriptor(key: "screenshotShelf.horizontalVisibleCards.v1", kind: .int) { value in
                guard let number = numericInt(value), (1...64).contains(number) else { return nil }
                return .int(number)
            },
            Descriptor(key: "screenshotShelf.verticalVisibleCards.v1", kind: .int) { value in
                guard let number = numericInt(value), (1...64).contains(number) else { return nil }
                return .int(number)
            },
            Descriptor(key: "screenshotShelf.horizontalCardWidth.v1", kind: .double) { value in
                guard let number = numericDouble(value), number.isFinite, number > 0 else { return nil }
                return .double(number)
            },
            Descriptor(key: "screenshotShelf.verticalCardWidth.v1", kind: .double) { value in
                guard let number = numericDouble(value), number.isFinite, number > 0 else { return nil }
                return .double(number)
            },
            Descriptor(key: ScreenshotShelfPreferences.retentionKey, kind: .int) { value in
                guard let number = numericInt(value), ScreenshotShelfPreferences.retentionOptions.contains(number) else { return nil }
                return .int(number)
            },
            Descriptor(key: ScreenshotShelfPreferences.countKey, kind: .int) { value in
                guard let number = numericInt(value), ScreenshotShelfStore.Limits.countOptions.contains(number) else { return nil }
                return .int(number)
            },
            Descriptor(key: "screenshotShelf.collectsClipboard.v1", kind: .bool),
            Descriptor(key: "screenshotShelf.excludedApps.v1", kind: .stringArray) { validateStringList($0) },
            Descriptor(key: "screenshotShelf.allowedSensitiveApps.v1", kind: .stringArray) { validateStringList($0) }
        ]

        for engine in SpeechEngineID.allCases {
            list.append(Descriptor(key: "speech.\(engine.rawValue).englishAccent.v1", kind: .string) { value in
                guard case .string(let raw) = value, SpeechEnglishAccent(rawValue: raw) != nil else { return nil }
                return .string(raw)
            })
            list.append(Descriptor(key: "speech.\(engine.rawValue).rate.v1", kind: .string) { value in
                guard case .string(let raw) = value, SpeechRate(rawValue: raw) != nil else { return nil }
                return .string(raw)
            })
        }

        for tool in ScreenshotEditorTool.allCases {
            list.append(Descriptor(key: "screenshotToolOptions.v1.\(tool.rawValue)", kind: .toolOptions) { value in
                guard case .toolOptions(let options) = value,
                      options.size.isFinite, options.size > 0,
                      options.opacity.isFinite, (0...1).contains(options.opacity),
                      options.fillOpacity.isFinite, (0...1).contains(options.fillOpacity),
                      options.cornerRadius.isFinite, options.cornerRadius >= 0,
                      options.color.count == 4, options.color.allSatisfy({ $0.isFinite && (0...1).contains($0) })
                else { return nil }
                return .toolOptions(options)
            })
        }

        list.append(contentsOf: shortcutDescriptors)
        return list
    }()

    static let byKey: [String: Descriptor] = Dictionary(uniqueKeysWithValues: descriptors.map { ($0.key, $0) })

    // MARK: - UserDefaults Bridge

    // Removing these modern keys can reactivate an unrelated legacy value on the destination.
    static func effectiveMigratedValue(for key: String, in defaults: UserDefaults?) -> ConfigurationSettingValue? {
        switch key {
        case ContentFontSize.preferenceKey: return .double(ContentFontSize(defaults: defaults).points)
        case AppUpdater.automaticDownloadsKey: return .bool(AppUpdater.storedAutomaticDownloads(in: defaults))
        default: return nil
        }
    }

    // Limits are applied on load and can permanently delete items outside the configuration backup.
    static func reducesRetention(for key: String, value: ConfigurationSettingValue?, in defaults: UserDefaults) -> Bool {
        let requested: Int?
        if case .int(let number) = value { requested = number } else { requested = nil }
        switch key {
        case HistoryStore.retentionKey:
            let target = requested.flatMap(HistoryRetention.init(rawValue:)) ?? HistoryStore.storedRetention(in: nil)
            return (target.limit ?? Int.max) < (HistoryStore.storedRetention(in: defaults).limit ?? Int.max)
        case ScreenshotShelfPreferences.countKey:
            return (requested ?? ScreenshotShelfStore.Limits.defaultCount) < ScreenshotShelfPreferences.storedLimits(defaults).count
        case ScreenshotShelfPreferences.retentionKey:
            let current = ScreenshotShelfPreferences.storedRetentionDays(defaults)
            guard let requested, requested > 0 else { return false }
            return current == 0 || requested < current
        default: return false
        }
    }

    static func readValue(for descriptor: Descriptor, from defaults: UserDefaults) -> ConfigurationSettingValue? {
        if let effective = effectiveMigratedValue(for: descriptor.key, in: defaults) { return effective }
        guard let raw = defaults.object(forKey: descriptor.key) else { return nil }
        switch descriptor.kind {
        case .bool:
            guard let bool = raw as? Bool else { return nil }
            return descriptor.validate(.bool(bool))
        case .int:
            guard let number = raw as? NSNumber else { return nil }
            return descriptor.validate(.int(number.intValue))
        case .double:
            guard let number = raw as? NSNumber else { return nil }
            return descriptor.validate(.double(number.doubleValue))
        case .string:
            guard let string = raw as? String else { return nil }
            return descriptor.validate(.string(string))
        case .stringArray:
            guard let array = raw as? [String] else { return nil }
            return descriptor.validate(.stringArray(array))
        case .shortcut(let allowsDoubleTap):
            if let data = raw as? Data,
               let shortcut = try? JSONDecoder().decode(KeyboardShortcut.self, from: data) {
                return validateShortcut(.shortcut(.custom(shortcut)), allowsDoubleTap: allowsDoubleTap)
            }
            if let bool = raw as? Bool, bool == false {
                return .shortcut(.cleared)
            }
            return nil
        case .toolbarItems:
            guard let data = raw as? Data,
                  let decoded = try? JSONDecoder().decode([String: ScreenshotToolbarPreferences.Item].self, from: data) else {
                return nil
            }
            return descriptor.validate(.toolbarItems(decoded))
        case .toolOptions:
            guard let data = raw as? Data,
                  let decoded = try? JSONDecoder().decode(ScreenshotToolOptions.self, from: data) else {
                return nil
            }
            if descriptor.key == spotlightKey {
                let effective = ScreenshotToolPreferences(defaults: defaults).options(for: .highlight)
                return descriptor.validate(.toolOptions(effective))
            }
            return descriptor.validate(.toolOptions(decoded))
        }
    }

    static func writeValue(_ value: ConfigurationSettingValue, for descriptor: Descriptor, to defaults: UserDefaults) {
        switch (descriptor.kind, value) {
        case (.bool, .bool(let flag)):
            defaults.set(flag, forKey: descriptor.key)
        case (.int, .int(let number)):
            defaults.set(number, forKey: descriptor.key)
        case (.double, .double(let number)):
            defaults.set(number, forKey: descriptor.key)
        case (.string, .string(let text)):
            defaults.set(text, forKey: descriptor.key)
        case (.stringArray, .stringArray(let list)):
            defaults.set(list, forKey: descriptor.key)
        case (.shortcut, .shortcut(let state)):
            switch state.shortcutState {
            case .custom:
                if let shortcut = state.shortcut, let data = try? JSONEncoder().encode(shortcut) {
                    defaults.set(data, forKey: descriptor.key)
                }
            case .cleared:
                defaults.set(false, forKey: descriptor.key)
            }
        case (.toolbarItems, .toolbarItems(let items)):
            if let data = try? JSONEncoder().encode(items) {
                defaults.set(data, forKey: descriptor.key)
            }
        case (.toolOptions, .toolOptions(let options)):
            if descriptor.key == spotlightKey {
                ScreenshotToolPreferences(defaults: defaults).save(options, for: .highlight)
            } else if let data = try? JSONEncoder().encode(options) {
                defaults.set(data, forKey: descriptor.key)
            }
        default:
            break
        }
    }

    static func validate(_ value: ConfigurationSettingValue, for descriptor: Descriptor) -> ConfigurationSettingValue? {
        switch descriptor.kind {
        case .bool:
            guard case .bool = value else { return nil }
            return descriptor.validate(value)
        case .int:
            guard let number = numericInt(value) else { return nil }
            return descriptor.validate(.int(number))
        case .double:
            guard let number = numericDouble(value), number.isFinite else { return nil }
            return descriptor.validate(.double(number))
        case .string:
            guard case .string = value else { return nil }
            return descriptor.validate(value)
        case .stringArray:
            guard case .stringArray = value else { return nil }
            return descriptor.validate(value)
        case .shortcut(let allowsDoubleTap):
            return validateShortcut(value, allowsDoubleTap: allowsDoubleTap)
        case .toolbarItems:
            guard case .toolbarItems = value else { return nil }
            return descriptor.validate(value)
        case .toolOptions:
            guard case .toolOptions = value else { return nil }
            return descriptor.validate(value)
        }
    }

    // MARK: - Validators

    private static func numericInt(_ value: ConfigurationSettingValue) -> Int? {
        switch value {
        case .int(let number): return number
        case .double(let number) where number.isFinite && number.rounded() == number && number >= Double(Int.min) && number <= Double(Int.max):
            return Int(number)
        default:
            return nil
        }
    }

    private static func numericDouble(_ value: ConfigurationSettingValue) -> Double? {
        switch value {
        case .double(let number): return number
        case .int(let number): return Double(number)
        default: return nil
        }
    }

    private static func validateUnitDouble(_ value: ConfigurationSettingValue) -> ConfigurationSettingValue? {
        guard let number = numericDouble(value), number.isFinite, (0...1).contains(number) else { return nil }
        return .double(number)
    }

    private static func validateHexColor(_ value: ConfigurationSettingValue) -> ConfigurationSettingValue? {
        guard case .string(let raw) = value else { return nil }
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
        guard cleaned.count == 6, cleaned.unicodeScalars.allSatisfy({
            (48...57).contains($0.value) || (65...70).contains($0.value)
        }) else { return nil }
        return .string(cleaned)
    }

    private static func validateStringList(_ value: ConfigurationSettingValue) -> ConfigurationSettingValue? {
        guard case .stringArray(let list) = value else { return nil }
        let cleaned = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var seen = Set<String>()
        return .stringArray(cleaned.filter { seen.insert($0).inserted })
    }

    private static func validateShortcut(_ value: ConfigurationSettingValue, allowsDoubleTap: Bool) -> ConfigurationSettingValue? {
        guard case .shortcut(let entry) = value else { return nil }
        switch entry.shortcutState {
        case .cleared:
            return .shortcut(.cleared)
        case .custom:
            guard let shortcut = entry.shortcut,
                  shortcut.isRecordable,
                  !shortcut.conflictsWithSystemShortcut,
                  (allowsDoubleTap || !shortcut.isDoubleTap)
            else { return nil }
            return .shortcut(.custom(shortcut))
        }
    }

    private static func validateToolbarItems(_ value: ConfigurationSettingValue) -> ConfigurationSettingValue? {
        guard case .toolbarItems(let items) = value else { return nil }
        let knownActions = Set(ScreenshotToolbarAction.allCases.map(\.rawValue))
        var filtered: [String: ScreenshotToolbarPreferences.Item] = [:]
        for (rawAction, item) in items where knownActions.contains(rawAction) {
            if let key = item.key, !ScreenshotToolbarPreferences.isValidKey(key.lowercased()) {
                continue
            }
            filtered[rawAction] = ScreenshotToolbarPreferences.Item(visible: item.visible, key: item.key?.lowercased())
        }
        return .toolbarItems(filtered)
    }
}
