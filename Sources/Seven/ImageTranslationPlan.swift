import Foundation

struct ImageTranslationPlan {
    typealias TranslateText = @MainActor @Sendable (String, String, String) async throws -> String
    typealias TranslateAppleBatch = @MainActor ([String], String, String) async throws -> [String]

    enum Engine {
        case text(TranslateText)
        case apple(any AppleTranslationAvailabilityChecking)
    }

    let service: TranslationProviderID
    let serviceName: String
    let engine: Engine
    let source: String
    let target: String
    let primary: String
    let secondary: String

    struct Outcome {
        let blocks: [ImageTranslationBlock]
        let issue: LocalizedMessage?
    }

    private struct Work: Hashable, Sendable {
        let text: String
        let source: String
    }

    @MainActor func translate(
        _ lines: [OCRTextLine], target override: String? = nil, source sourceOverride: String? = nil,
        apple translateApple: TranslateAppleBatch,
        willTranslate: (String) -> Void = { _ in },
        didTranslateSome: ([ImageTranslationBlock]) -> Void = { _ in }
    ) async throws -> Outcome {
        var blocks = ImageTranslationBlock.group(lines)
        guard !blocks.isEmpty else { throw ScreenshotTranslationError.noText }
        let fixedSource = sourceOverride ?? source
        let timecodes = blocks.filter { ImageTranslationTextPolicy.isPlayerTimecode($0.original) }.map(\.rect)
        let handles = blocks.filter { $0.original.hasPrefix("@") && ImageTranslationTextPolicy.preservesWholeBlock($0.original) }
        let memberActions = blocks.filter { ["invite", "invited", "added"].contains($0.original.lowercased()) }
        let eligible = blocks.indices.filter { index in
            let block = blocks[index]
            guard block.original.unicodeScalars.contains(where: CharacterSet.letters.contains),
                  !ImageTranslationTextPolicy.preservesWholeBlock(block.original),
                  !handles.contains(where: { Self.isDisplayName(block, nextTo: $0) }),
                  !(memberActions.contains(where: { Self.isNextToMemberAction(block.rect, $0.rect) })
                    && ImageTranslationTextPolicy.isIsolatedProperName(block.original)) else { return false }
            return !ImageTranslationTextPolicy.isShortPlayerGlyph(block.original)
                || !timecodes.contains { abs($0.midY - block.rect.midY) <= max($0.height, block.rect.height) * 0.45
                    && abs($0.midX - block.rect.midX) <= 0.32 }
        }
        let readable = eligible.map { blocks[$0] }.filter {
            ImageTranslationRecognitionQuality.canTranslate($0.original, confidence: $0.confidence)
        }
        let wholeText = readable.map(\.original).joined(separator: "\n")
        let prose = readable.filter { $0.original.unicodeScalars.filter(CharacterSet.letters.contains).count >= 12 }
            .map(\.original).joined(separator: "\n")
        let languageSample = prose.isEmpty ? wholeText : prose
        let imageDetection = LanguageCatalog.localDetection(for: languageSample, primary: primary, secondary: secondary)
        let imageSource = fixedSource == LanguageCatalog.automatic ? (imageDetection.code ?? fixedSource) : fixedSource
        let target = LanguageRouting.resolvedTarget(
            for: wholeText, source: imageSource, target: override ?? self.target, primary: primary, secondary: secondary
        )
        willTranslate(target)
        var locations: [Work: [Int]] = [:]
        var work: [Work] = []
        for index in eligible {
            let block = blocks[index]
            guard ImageTranslationRecognitionQuality.canTranslate(block.original, confidence: block.confidence) else {
                blocks[index].issue = .uncertainRecognition
                continue
            }
            let blockSource = fixedSource == LanguageCatalog.automatic
                ? recognizedSource(for: block.original, imageDetection: imageDetection, languageSample: languageSample) : fixedSource
            guard blockSource != target else { continue }
            let item = Work(text: block.original, source: blockSource)
            if locations[item] == nil { work.append(item) }
            locations[item, default: []].append(index)
        }

        var firstIssue: LocalizedMessage?
        var remainingCount = work.count
        func accept(_ item: Work, _ result: Result<String, Error>) {
            remainingCount -= 1
            let output = result.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            for index in locations[item, default: []] {
                switch output {
                case .success(let text) where !text.isEmpty: blocks[index].translation = text
                case .success:
                    blocks[index].issue = .translationFailed(TranslationError.empty.issue)
                    firstIssue = firstIssue ?? TranslationError.empty.issue
                case .failure(let error):
                    let issue = Self.issue(for: error)
                    blocks[index].issue = .translationFailed(issue)
                    firstIssue = firstIssue ?? issue
                }
            }
        }
        func publishIntermediate() {
            if remainingCount > 0 { didTranslateSome(blocks) }
        }

        switch engine {
        case .text(let translateText):
            try await withThrowingTaskGroup(of: (Work, Result<String, Error>).self) { group in
                var remaining = work.makeIterator()
                func enqueue() {
                    guard let item = remaining.next() else { return }
                    group.addTask {
                        do {
                            try Task.checkCancellation()
                            try validate(source: item.source, target: target)
                            let text = ImageTranslationTextPolicy.prepare(item.text)
                            let response = try await translateText(text.masked, item.source, target)
                            if let restored = text.restore(response) { return (item, .success(restored)) }
                            var parts: [String] = []
                            for piece in text.piecesToTranslate {
                                try Task.checkCancellation()
                                parts.append(try await translateText(piece, item.source, target))
                            }
                            return (item, .success(try text.reassemble(parts)))
                        } catch { return (item, .failure(error)) }
                    }
                }
                for _ in 0..<min(work.count, 4) { enqueue() }
                while let (item, result) = try await group.next() {
                    try Task.checkCancellation()
                    accept(item, result)
                    enqueue()
                    publishIntermediate()
                }
            }
        case .apple(let availability):
            func translateInstalled(_ texts: [String], _ source: String, _ target: String) async throws -> [String] {
                do { return try await translateApple(texts, source, target) } catch where AppleInstalledTranslation.isLanguagePackMissing(error) {
                    let languages = await availability.missingLanguages(source: source, target: target)
                    try Task.checkCancellation()
                    throw TranslationError.configuration(.key("downloadTheLanguagePacksToUseApple", .languages(languages)))
                }
            }
            let groups = Dictionary(grouping: work, by: \.source)
            for source in groups.keys.sorted() {
                try Task.checkCancellation()
                let entries = groups[source, default: []]
                do {
                    try validate(source: source, target: target)
                    guard source != LanguageCatalog.automatic else {
                        throw TranslationError.unsupportedLanguage(.key("imageTranslation.sourceUnknown"))
                    }
                    let status = await availability.availability(source: source, target: target)
                    try Task.checkCancellation()
                    switch status {
                    case .installed: break
                    case .unsupported:
                        throw unsupportedPair(source: source, target: target)
                    case .requiresDownload(let languages):
                        throw TranslationError.configuration(.key("downloadTheLanguagePacksToUseApple", .languages(languages.isEmpty ? [source, target] : languages)))
                    }
                    let prepared = entries.map { ImageTranslationTextPolicy.prepare($0.text) }
                    let response = try await translateInstalled(prepared.map(\.masked), source, target)
                    guard response.count == entries.count else { throw TranslationError.malformed }
                    try Task.checkCancellation()
                    for ((item, text), protected) in zip(zip(entries, response), prepared) {
                        do {
                            if let restored = protected.restore(text) {
                                accept(item, .success(restored))
                            } else {
                                let pieces = try await translateInstalled(protected.piecesToTranslate, source, target)
                                try Task.checkCancellation()
                                accept(item, .success(try protected.reassemble(pieces)))
                            }
                        } catch is CancellationError { throw CancellationError() }
                        catch { accept(item, .failure(error)) }
                    }
                    publishIntermediate()
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    for item in entries { accept(item, .failure(error)) }
                }
            }
        }
        try Task.checkCancellation()
        return Outcome(blocks: blocks, issue: firstIssue)
    }

    private static func isDisplayName(_ block: ImageTranslationBlock, nextTo handle: ImageTranslationBlock) -> Bool {
        let height = max(block.rect.height, handle.rect.height)
        let gap = handle.rect.minX - block.rect.maxX
        guard gap >= -height * 0.25, gap <= height * 4,
              abs(handle.rect.midY - block.rect.midY) <= height * 0.45 else { return false }
        return block.original.caseInsensitiveCompare(String(handle.original.dropFirst())) == .orderedSame
    }

    private static func isNextToMemberAction(_ name: CGRect, _ action: CGRect) -> Bool {
        let height = max(name.height, action.height)
        let gap = action.minX - name.maxX
        return gap >= 0 && gap <= height * 8 && abs(action.midY - name.midY) <= height * 0.95
    }

    private func recognizedSource(for text: String, imageDetection: LocalLanguageDetection,
                                  languageSample: String) -> String {
        let detection = LanguageCatalog.localDetection(for: text, primary: primary, secondary: secondary)
        if detection.evidence == .confident, let code = detection.code { return code }
        if imageDetection.evidence == .confident, let code = imageDetection.code {
            let latin = #"\p{Latin}"#
            let nonLatinLetter = #"(?=\p{L})[^\p{Latin}]"#
            let sameLatinScript = text.range(of: nonLatinLetter, options: .regularExpression) == nil
                && languageSample.range(of: latin, options: .regularExpression) != nil
                && languageSample.range(of: nonLatinLetter, options: .regularExpression) == nil
            if detection.code == code || sameLatinScript { return code }
        }
        // Apple needs an explicit source even for a single short label.
        if case .apple = engine, let code = detection.code, code == imageDetection.code,
           ServiceLanguageSupport.unsupportedLanguage(service, source: code, target: LanguageCatalog.automatic) == nil {
            return code
        }
        return LanguageCatalog.automatic
    }

    private func validate(source: String, target: String) throws {
        guard ServiceLanguageSupport.unsupportedLanguage(service, source: source, target: target) != nil else { return }
        let auto = LanguageCatalog.automatic
        if ServiceLanguageSupport.unsupportedLanguage(service, source: auto, target: target) != nil {
            throw TranslationError.unsupportedLanguage(.key("imageTranslation.unsupportedTarget", .text(serviceName), .language(target)))
        }
        if ServiceLanguageSupport.unsupportedLanguage(service, source: source, target: auto) != nil {
            throw TranslationError.unsupportedLanguage(.key("imageTranslation.unsupportedSource", .text(serviceName), .language(source)))
        }
        throw unsupportedPair(source: source, target: target)
    }

    private func unsupportedPair(source: String, target: String) -> TranslationError {
        .unsupportedLanguage(.key("imageTranslation.unsupportedPair", .text(serviceName), .language(source), .language(target)))
    }

    static func issue(for error: Error) -> LocalizedMessage {
        if let error = error as? ScreenshotTranslationError, error == .noText {
            return .key("imageTranslation.noText")
        }
        return (error as? LocalizableIssue)?.issue ?? .key("imageTranslation.failed")
    }
}
