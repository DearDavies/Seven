import AppKit
import SwiftUI
import XCTest
@testable import Seven

@MainActor final class OCRAIServiceStoreTests: XCTestCase {
    func testCopyIsDraftAndSavedServicesAndCredentialsStayIndependent() throws {
        let suite = "SevenTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let translationKeys = FileCredentialStore(directory: directory)
        let ocrKeys = FileCredentialStore(directory: directory.appending(path: "OCR"))
        let model = TranslationModel(credentials: translationKeys, settings: SettingsStore(defaults: defaults))
        let id = model.addService(.openAI)
        var translation = try XCTUnwrap(model.instance(id))
        translation.model = "translation-fixture"
        translation.timeoutSeconds = 120
        model.updateService(translation)
        try model.saveServiceKey(id, key: "fixture-key")
        model.rememberVerifiedAPIStyle(.openAICompatible, configuration: translation.configuration)
        let source = try XCTUnwrap(model.instance(id))
        XCTAssertEqual(source.configuration.apiStyle, .openAICompatible)

        let store = OCRAIServiceStore(defaults: defaults, credentials: ocrKeys)
        var (draft, key) = try OCRAIServiceStore.copyDraft(source, from: model)
        XCTAssertEqual(draft.apiStyle, .openAIResponses)
        XCTAssertEqual(draft.baseAddress, source.baseAddress)
        XCTAssertEqual(draft.timeoutSeconds, 120)
        XCTAssertEqual(draft.configuration.timeoutSeconds, 120)
        XCTAssertEqual(key, "fixture-key")
        XCTAssertTrue(store.services.isEmpty)
        XCTAssertEqual(try ocrKeys.read(account: draft.configuration.credentialAccount), "")

        draft.model = "image-fixture"
        draft.manualModels = ["image-fixture"]
        draft.fetchedModels = ["catalog-fixture"]
        let editor = SettingsOCRServiceDraft()
        editor.openCopy(draft, key: key)
        XCTAssertFalse(editor.hasChanges)
        XCTAssertTrue(editor.canSave)
        var departed = false
        editor.requestDeparture { departed = true }
        XCTAssertTrue(editor.confirmsDeparture)
        XCTAssertFalse(departed)
        XCTAssertTrue(store.services.isEmpty)
        XCTAssertEqual(try ocrKeys.read(account: draft.configuration.credentialAccount), "")

        editor.finishDeparture(in: store, saving: true)
        XCTAssertTrue(departed)
        XCTAssertFalse(editor.confirmsDeparture)
        let reloaded = OCRAIServiceStore(defaults: defaults, credentials: ocrKeys)
        XCTAssertEqual(reloaded.services, [draft])
        XCTAssertEqual(try reloaded.credential(for: draft), key)
        XCTAssertEqual(try translationKeys.read(account: draft.configuration.credentialAccount), "")
        XCTAssertEqual(try ocrKeys.read(account: source.configuration.credentialAccount), "")

        try model.saveServiceKey(id, key: "new-translation-key")
        try model.deleteService(id)
        XCTAssertEqual(try reloaded.credential(for: draft), "fixture-key")
        let otherID = model.addService(.openAI)
        try model.saveServiceKey(otherID, key: "another-translation-key")
        try reloaded.delete(draft)
        XCTAssertEqual(try reloaded.credential(for: draft), "")
        XCTAssertEqual(try model.resolvedCredential(for: XCTUnwrap(model.instance(otherID)).configuration),
                       "another-translation-key")
    }

    func testLegacyPreferredServiceDoesNotOverrideSavedMenuOrder() throws {
        let suite = "SevenTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let credentials = FileCredentialStore(directory: directory)
        let store = OCRAIServiceStore(defaults: defaults, credentials: credentials)
        let first = OCRAIServiceDefinition(provider: .openAI)
        let second = OCRAIServiceDefinition(provider: .gemini)
        try store.save(first, key: "fixture-key")
        try store.save(second, key: "fixture-key")
        let saved = try XCTUnwrap(defaults.data(forKey: OCRAIServiceStore.storageKey))
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        legacy["preferred"] = second.id.uuidString
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: OCRAIServiceStore.storageKey)
        let reloaded = OCRAIServiceStore(defaults: defaults, credentials: credentials)
        XCTAssertEqual(reloaded.menuServices().map(\.id), [first.id, second.id])
        try reloaded.moveServices(from: IndexSet(integer: 1), to: 0)
        XCTAssertEqual(reloaded.menuServices().map(\.id), [second.id, first.id])
        try reloaded.setEnabled(second, false)
        XCTAssertEqual(reloaded.menuServices().map(\.id), [first.id])
        let reopened = OCRAIServiceStore(defaults: defaults, credentials: credentials)
        XCTAssertEqual(reopened.services.map(\.id), [second.id, first.id])
        XCTAssertEqual(reopened.menuServices().map(\.id), [first.id])
    }

    func testMenuRejectsChangesAndOnlyExposesEnabledValidServices() throws {
        let suite = "SevenTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = OCRAIServiceStore(defaults: defaults, credentials: FileCredentialStore(directory: directory))
        var first = OCRAIServiceDefinition(provider: .custom)
        first.baseAddress = "http://localhost:11434/v1"
        first.model = "vision-fixture"
        try store.save(first, key: "")
        let previous = try XCTUnwrap(store.menuServices().first)
        XCTAssertNoThrow(try previous.makeRecognizer())
        first.baseAddress = "http://localhost:12345/v1"
        try store.save(first, key: "")
        XCTAssertThrowsError(try previous.makeRecognizer())
        XCTAssertNoThrow(try store.menuServices().first?.makeRecognizer())
        try store.setEnabled(first, false)
        XCTAssertTrue(store.menuServices().isEmpty)
        var remote = first
        remote.baseAddress = "https://fixture.invalid/v1"
        XCTAssertThrowsError(try store.save(remote, key: ""))
    }

    func testAddedServiceStaysSavedBeforeAnyEditingButCannotBeUsedForOCR() throws {
        let suite = "SevenTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let credentials = FileCredentialStore(directory: directory)
        let store = OCRAIServiceStore(defaults: defaults, credentials: credentials)
        let service = try store.addService(.openAI)
        XCTAssertFalse(FileManager.default.fileExists(atPath: credentials.fileURL.path))
        let draft = SettingsOCRServiceDraft()
        draft.load(service, from: store)
        var left = false
        draft.requestDeparture { left = true }
        XCTAssertTrue(left)
        XCTAssertFalse(draft.confirmsDeparture)

        let reopened = OCRAIServiceStore(defaults: defaults, credentials: credentials)
        XCTAssertEqual(reopened.services.map(\.id), [service.id])
        XCTAssertTrue(reopened.menuServices().isEmpty)
        draft.load(try XCTUnwrap(reopened.services.first), from: reopened)
        draft.key = "fixture-key"
        XCTAssertTrue(draft.save(in: reopened))
        XCTAssertEqual(reopened.menuServices().map(\.id), [service.id])
        try reopened.delete(service)
        XCTAssertTrue(reopened.services.isEmpty)
    }

    func testDeleteUntouchedPresetThroughSettingsRemovesItWithoutConfirmation() async throws {
        _ = NSApplication.shared
        let suite = "SevenTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let credentials = FileCredentialStore(directory: directory)
        let store = OCRAIServiceStore(defaults: defaults, credentials: credentials)
        let model = TranslationModel(credentials: credentials, settings: SettingsStore(defaults: defaults))
        let draft = SettingsOCRServiceDraft()
        draft.load(try store.addService(.openAI), from: store)
        let host = NSHostingView(rootView: SettingsOCRServices(store: store, translations: model, draft: draft,
            recognitionLanguage: .constant(LanguageCatalog.automatic)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 550),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let actions = try XCTUnwrap(screenshotDescendants(of: host).compactMap { $0 as? NSSegmentedControl }
            .first { $0.segmentCount == 2 && $0.toolTip(forSegment: 1) == L10n.text("deleteService") })
        // The real control is momentary, so a synthetic click must retain its selected segment until dispatch.
        actions.trackingMode = .selectOne
        actions.selectedSegment = 1
        XCTAssertEqual(actions.selectedSegment, 1)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(actions.action), to: actions.target, from: actions))
        XCTAssertTrue(store.services.isEmpty)
        XCTAssertNil(draft.selected)
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        let language = try XCTUnwrap(screenshotDescendants(of: host).compactMap { $0 as? NSPopUpButton }
            .first { $0.accessibilityLabel() == L10n.text("ocrLanguage") })
        XCTAssertEqual(language.selectedItem?.title, L10n.text("detectAutomatically2"))
        let configured = try store.addService(.openAI)
        try store.save(configured, key: "fixture-key")
        XCTAssertTrue(store.requiresDeletionConfirmation(for: configured))
    }

    func testCopyWithMissingCredentialsKeepsDraftAfterFailedSave() throws {
        let suite = "SevenTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = OCRAIServiceStore(defaults: defaults, credentials: FileCredentialStore(directory: directory))
        let draft = SettingsOCRServiceDraft()
        let service = OCRAIServiceDefinition(provider: .gemini)
        draft.openCopy(service, key: "")
        XCTAssertFalse(draft.hasChanges)
        XCTAssertFalse(draft.canSave)

        var departed = false
        draft.requestDeparture { departed = true }
        XCTAssertTrue(draft.confirmsDeparture)
        draft.finishDeparture(in: store, saving: true)
        XCTAssertFalse(departed)
        XCTAssertEqual(draft.selected, service.id)
        XCTAssertEqual(draft.message, L10n.text("enterAnAPIKey"))
        XCTAssertTrue(store.services.isEmpty)

        draft.requestDeparture { departed = true }
        draft.finishDeparture(in: store, saving: false)
        XCTAssertTrue(departed)
        XCTAssertNil(draft.selected)
    }

    func testCopiedDraftCanStayDiscardOrSaveBeforeDeparting() throws {
        let suite = "SevenTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = OCRAIServiceStore(defaults: defaults, credentials: FileCredentialStore(directory: directory))
        let draft = SettingsOCRServiceDraft()
        let service = OCRAIServiceDefinition(provider: .gemini)
        var departures = 0
        draft.openCopy(service, key: "fixture-key")
        draft.requestDeparture { departures += 1 }
        XCTAssertTrue(draft.confirmsDeparture)
        draft.cancelDeparture()
        XCTAssertEqual(departures, 0)
        XCTAssertTrue(store.services.isEmpty)
        XCTAssertEqual(draft.selected, service.id)

        draft.requestDeparture { departures += 1 }
        draft.finishDeparture(in: store, saving: false)
        XCTAssertEqual(departures, 1)
        XCTAssertTrue(store.services.isEmpty)
        XCTAssertNil(draft.selected)

        draft.openCopy(service, key: "fixture-key")
        draft.requestDeparture { departures += 1 }
        draft.finishDeparture(in: store, saving: true)
        XCTAssertEqual(departures, 2)
        XCTAssertEqual(store.services.first?.id, service.id)
        XCTAssertEqual(try store.credential(for: service), "fixture-key")
        XCTAssertFalse(draft.needsDepartureConfirmation)
    }

    func testOCRPresetsUseDedicatedVisionModelsAndOldServiceDataDefaultsToSixtySeconds() throws {
        let presets = OCRAIServiceDefinition.presets
        XCTAssertEqual(presets.first { $0.provider == .deepSeek }?.model, "deepseek-flash")
        XCTAssertEqual(presets.filter { $0.provider == .custom }.count, 1)
        for preset in presets where preset.provider != .custom {
            let service = OCRAIServiceDefinition(provider: preset.provider)
            XCTAssertFalse(service.model.isEmpty)
            XCTAssertEqual(service.model, preset.model)
            XCTAssertNoThrow(try service.recognizer(key: "fixture-key"))
        }
        var service = OCRAIServiceDefinition(provider: .openAI)
        service.timeoutSeconds = 120
        let data = try JSONEncoder().encode(service)
        XCTAssertEqual(try JSONDecoder().decode(OCRAIServiceDefinition.self, from: data).timeoutSeconds, 120)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old.removeValue(forKey: "savedTimeoutSeconds")
        let migrated = try JSONDecoder().decode(OCRAIServiceDefinition.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(migrated.timeoutSeconds, 60)
        XCTAssertEqual(migrated.id, service.id)
    }

    func testGeminiUsesEditedModelInRequestPath() throws {
        var service = OCRAIServiceDefinition(provider: .gemini)
        service.baseAddress = "https://fixture.invalid/v1beta/models/old:generateContent"
        service.model = " models/vision-fixture "
        let recognizer = try service.recognizer(key: "fixture-key")
        let endpoint = try AIImageTextRecognizer.endpoint(for: recognizer.configuration)
        XCTAssertEqual(endpoint.path, "/v1beta/models/vision-fixture:generateContent")
    }

    func testRefreshingFetchedModelsDoesNotTriggerDepartureConfirmation() throws {
        let suite = "OCRAIServiceStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = OCRAIServiceStore(defaults: defaults, credentials: FileCredentialStore(directory: directory))
        let service = OCRAIServiceDefinition(provider: .openAI)
        try store.save(service, key: "fixture-key")

        let draft = SettingsOCRServiceDraft()
        draft.load(store.services.first, from: store)
        draft.service.fetchedModels = ["gpt-5-mini", "gpt-5"]
        XCTAssertFalse(draft.hasChanges)
        XCTAssertFalse(draft.needsDepartureConfirmation)

        var departed = false
        draft.requestDeparture { departed = true }
        XCTAssertFalse(draft.confirmsDeparture)
        XCTAssertTrue(departed)
    }
}
