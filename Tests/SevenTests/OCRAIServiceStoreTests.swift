import Foundation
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
        model.updateService(translation)
        try model.saveServiceKey(id, key: "fixture-key")
        model.rememberVerifiedAPIStyle(.openAICompatible, configuration: translation.configuration)
        let source = try XCTUnwrap(model.instance(id))
        XCTAssertEqual(source.configuration.apiStyle, .openAICompatible)

        let store = OCRAIServiceStore(defaults: defaults, credentials: ocrKeys)
        var (draft, key) = try OCRAIServiceStore.copyDraft(source, from: model)
        XCTAssertEqual(draft.apiStyle, .openAIResponses)
        XCTAssertEqual(draft.baseAddress, source.baseAddress)
        XCTAssertEqual(key, "fixture-key")
        XCTAssertTrue(store.services.isEmpty)
        XCTAssertEqual(try ocrKeys.read(account: draft.configuration.credentialAccount), "")

        draft.model = "image-fixture"
        try store.save(draft, key: key)
        try store.setPreferred(draft.id)
        let reloaded = OCRAIServiceStore(defaults: defaults, credentials: ocrKeys)
        XCTAssertEqual(reloaded.services, [draft])
        XCTAssertEqual(reloaded.preferred, draft.id)
        XCTAssertEqual(try reloaded.credential(for: draft), key)
        XCTAssertEqual(try translationKeys.read(account: draft.configuration.credentialAccount), "")
        XCTAssertEqual(try ocrKeys.read(account: source.configuration.credentialAccount), "")

        try model.saveServiceKey(id, key: "new-translation-key")
        try model.deleteService(id)
        XCTAssertEqual(try reloaded.credential(for: draft), "fixture-key")
        let otherID = model.addService(.openAI)
        try model.saveServiceKey(otherID, key: "another-translation-key")
        try reloaded.delete(draft)
        XCTAssertNil(reloaded.preferred)
        XCTAssertEqual(try reloaded.credential(for: draft), "")
        XCTAssertEqual(try model.resolvedCredential(for: XCTUnwrap(model.instance(otherID)).configuration),
                       "another-translation-key")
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

    func testGeminiUsesEditedModelInRequestPath() throws {
        var service = OCRAIServiceDefinition(provider: .gemini)
        service.baseAddress = "https://fixture.invalid/v1beta/models/old:generateContent"
        service.model = " models/vision-fixture "
        let recognizer = try service.recognizer(key: "fixture-key")
        let endpoint = try AIImageTextRecognizer.endpoint(for: recognizer.configuration)
        XCTAssertEqual(endpoint.path, "/v1beta/models/vision-fixture:generateContent")
    }
}
