import AppKit
import Vision

struct ScreenshotRedactionRules {
    private let phone = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue)

    private static let credentials = expression(
        #"(?<![A-Za-z0-9_-])(?:AKIA[A-Z0-9]{16}|ASIA[A-Z0-9]{16}|AIza[\w-]{35}|gh[pousr]_[A-Za-z0-9]{30,255}|github_pat_[A-Za-z0-9_]{30,255}|(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,255}|sk-(?:proj-|ant-)?[A-Za-z0-9_-]{20,255}|xox[baprs]-[A-Za-z0-9-]{12,255})(?![A-Za-z0-9_-])"#)
    static let credentialField = #"(?i:\b(?:api[_ -]?key|access[_ -]?token|secret[_ -]?key|client[_ -]?secret))["'”’]?"#
    static let credentialValue = #"[A-Za-z0-9_+./=-]{16,255}(?![A-Za-z0-9_+./=-])"#
    private static let labeledCredential = expression(
        #"(?:\b(?i:bearer)\s+|"# + credentialField + #"\s*[:=]\s*["'“‘]?)("# + credentialValue + ")")
    static let githubAppToken = expression(
        #"(?<![A-Za-z0-9_-])ghs_[0-9]{1,20}_[\p{L}\p{Nd}_-]{8,512}\.[\p{L}\p{Nd}_-]{3,4096}\.[\p{L}\p{Nd}_-]{8,2048}(?![\p{L}\p{Nd}_.-])"#)
    private static let jwt = expression(
        #"(?<![\w.-])([A-Za-z0-9_-]{8,512})\.[A-Za-z0-9_-]{3,4096}\.[A-Za-z0-9_-]{8,2048}(?![\w.-])"#)
    // A labeled token can still be sensitive when OCR changes one of its Base64URL characters.
    private static let labeledJWT = expression(
        #"(?i:\bJWT)\s*[:=]\s*["']?([eе][yу][\p{L}\p{Nd}_-]{6,510}\.[\p{L}\p{Nd}_-]{3,4096}\.[\p{L}\p{Nd}_-]{8,2048})(?![\p{L}\p{Nd}_.-])"#)
    static let emailField = #"(?i:\b(?:email|e-mail))["'”’]?"#
    static let emailAtom = #"[A-Z0-9!#$%&'*+/=?^_{}|~-]+"#
    private static let domainLabel = #"[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?"#
    private static let emailBoundary = #"[A-Z]{2,63}(?![A-Z0-9_-]|\p{Latin})"#
    private static let email = expression(
        #"(?i)(?<![A-Z0-9.!#$%&'*+/=?^_{}|~-])"# + emailAtom + #"(?:\."# + emailAtom + #")*@"#
        + domainLabel + #"(?:\."# + domainLabel + #")*\."# + emailBoundary)
    private static let spacedDomain = domainLabel + #"(?:\h*\.\h*"# + domainLabel + #")*\h*\.\h*"# + emailBoundary
    private static let labeledEmail = expression(
        #"(?i)"# + emailField + #"\s*[:=：]\s*["'“‘]?("# + emailAtom + #"(?:\h*\.\h*"# + emailAtom
        + #")*\h*[@＠]\h*"# + spacedDomain + ")")
    // Vision sometimes reads the at sign as C beside Han text. Require an explicit email label and a dotted local part.
    private static let cjkEmailLookAlike = expression(
        #"(?i)(?:邮箱|郵箱|電子郵件|电子邮件|邮件地址|郵件地址|電郵)\h*[:=：]?\h*["'“‘]?(("# + emailAtom
        + #"(?:\h*\.\h*"# + emailAtom + #")+)\h*(?-i:[@＠CС])\h*("# + spacedDomain + "))")
    private static let internationalPhone = expression(
        #"(?<![\p{L}\p{N}])\+[1-9]\p{Nd}{0,2}[ \u00a0().-]*\p{Nd}(?:[ \u00a0().-]*\p{Nd}){6,13}(?![ \u00a0().-]*\p{Nd})(?![\p{L}\p{N}])"#)
    private static let labeledPhone = expression(
        #"(?<![\p{L}\p{N}+])(?:\(\p{Nd}{2,5}\)|\p{Nd})[\p{Nd}. \u00a0-]{5,30}\p{Nd}(?![\p{L}\p{N}])"#)
    private static let phoneContext = expression(
        #"(?i)(?:\b(?:tel(?:ephone|[ée]fono)?|phone|mobile|cell|fax|tél(?:éphone)?|telefon|handy|whatsapp)\b|电话|電話|手机|手機|携帯|電話番号|전화|휴대폰)[\s.:：=]*$"#)
    private static let nonPhoneContext = expression(
        #"(?i)(?:\b(?:version|build|order|invoice|id|ticket|timestamp|date|width|height|padding|margin|rgb|rgba|hsl)\b|版本|订单|訂單|日時|날짜)[\s#.:：=(]*$"#)
    private static let dateOrVersion = expression(
        #"(?i)(?:(?<![\d.])(?:\d{4}[-/.](?:0?[1-9]|1[0-2])[-/.](?:0?[1-9]|[12]\d|3[01])|(?:0?[1-9]|[12]\d|3[01])[-/.](?:0?[1-9]|[12]\d|3[01])[-/.]\d{2,4})(?![\d.])|\b\d{1,2}:\d{2}(?::\d{2})?\b|\bv\d+(?:\.\d+){1,}\b|(?<![\d.])\d+(?:\.\d+){2,3}(?![\d.])|\d(?:px|pt|em|rem|vh|vw)\b)"#)
    // OCR may drop or combine a few of the printed hyphens around a boundary.
    private static let privateKeyBoundary = expression(
        #"^\s*[-\u2010-\u2015\u2212]{3,8}\s*(BEGIN|END) ([A-Z ]*PRIVATE KEY)\s*[-\u2010-\u2015\u2212]{3,8}\s*$"#)
    // Vision can read Base64 letters as their Cyrillic look-alikes. The block still needs matching boundaries.
    private static let privateKeyPayload = expression(#"^\s*[A-Za-z0-9+/АВЕКМНОРСТУХІЈЅаеорсухіјѕ]{12,}={0,2}\s*$"#)

    enum PrivateKeyRow: Equatable, Sendable {
        case begin(String), payload, end(String)
    }

    static let minimumOCRConfidence: Float = 0.25
    static let standardOCRConfidence: Float = 0.45

    func ranges(in text: String, confidence: Float = 1) -> [Range<String.Index>] {
        guard confidence >= Self.minimumOCRConfidence else { return [] }
        let nsRange = NSRange(text.startIndex..., in: text)
        guard confidence >= Self.standardOCRConfidence else {
            return Self.cjkEmailRanges(in: text, range: nsRange).compactMap { Range($0, in: text) }
        }
        var ranges = Self.githubAppToken?.matches(in: text, range: nsRange).map(\.range) ?? []
        for match in Self.credentials?.matches(in: text, range: nsRange) ?? [] where !Self.overlaps(match.range, ranges) {
            ranges.append(match.range)
        }
        for match in Self.labeledCredential?.matches(in: text, range: nsRange) ?? [] {
            let token = match.range(at: 1)
            guard let range = Range(token, in: text), Self.isLabeledCredential(text[range]),
                  !ranges.contains(where: { NSIntersectionRange($0, token) == token }) else { continue }
            ranges.removeAll { NSIntersectionRange($0, token) == $0 }
            ranges.append(token)
        }
        for match in Self.jwt?.matches(in: text, range: nsRange) ?? [] {
            guard !Self.overlaps(match.range, ranges), let headerRange = Range(match.range(at: 1), in: text),
                  Self.isJWTHeader(text[headerRange]) else { continue }
            ranges.append(match.range)
        }
        for match in Self.labeledJWT?.matches(in: text, range: nsRange) ?? [] {
            let token = match.range(at: 1)
            if !Self.overlaps(token, ranges) { ranges.append(token) }
        }
        for match in Self.labeledEmail?.matches(in: text, range: nsRange) ?? [] {
            let token = match.range(at: 1)
            guard let range = Range(token, in: text), !Self.overlaps(token, ranges),
                  Self.isCompleteEmail(text[range].filter { !$0.isWhitespace }.replacingOccurrences(of: "＠", with: "@"))
            else { continue }
            ranges.append(token)
        }
        for token in Self.cjkEmailRanges(in: text, range: nsRange) where !Self.overlaps(token, ranges) {
            ranges.append(token)
        }
        for match in Self.email?.matches(in: text, range: nsRange) ?? [] {
            guard !Self.overlaps(match.range, ranges), let range = Range(match.range, in: text),
                  Self.isCompleteEmail(String(text[range])) else { continue }
            ranges.append(match.range)
        }

        let blockedPhoneRanges = Self.dateOrVersion?.matches(in: text, range: nsRange).map(\.range) ?? []
        let phoneMatches = (Self.internationalPhone?.matches(in: text, range: nsRange) ?? [])
            + (phone?.matches(in: text, range: nsRange) ?? [])
            + (Self.labeledPhone?.matches(in: text, range: nsRange).filter {
                guard let range = Range($0.range, in: text) else { return false }
                return Self.hasPhoneLabel(text[..<range.lowerBound])
            } ?? [])
        for match in phoneMatches {
            guard let range = Range(match.range, in: text),
                  !(blockedPhoneRanges + ranges).contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                  Self.isPhone(text[range], after: text[..<range.lowerBound], before: text[range.upperBound...])
            else { continue }
            ranges.append(match.range)
        }
        return ranges.compactMap { Range($0, in: text) }
    }

    func privateKeyRow(_ text: String) -> PrivateKeyRow? {
        let range = NSRange(text.startIndex..., in: text)
        if let match = Self.privateKeyBoundary?.firstMatch(in: text, range: range),
           let kind = Range(match.range(at: 1), in: text),
           let label = Range(match.range(at: 2), in: text) {
            return text[kind] == "BEGIN" ? .begin(String(text[label])) : .end(String(text[label]))
        }
        return Self.privateKeyPayload?.firstMatch(in: text, range: range) == nil ? nil : .payload
    }

    private static func cjkEmailRanges(in text: String, range: NSRange) -> [NSRange] {
        (cjkEmailLookAlike?.matches(in: text, range: range) ?? []).compactMap { match in
            guard let local = Range(match.range(at: 2), in: text),
                  let domain = Range(match.range(at: 3), in: text) else { return nil }
            let reconstructed = (text[local] + "@" + text[domain]).filter { !$0.isWhitespace }
            return isCompleteEmail(reconstructed) ? match.range(at: 1) : nil
        }
    }

    static func isLabeledCredential(_ value: Substring) -> Bool {
        let lowercase = value.lowercased()
        return value.contains(where: \.isLetter) && value.contains(where: \.isNumber)
            && !lowercase.hasPrefix("example") && !lowercase.hasPrefix("placeholder")
    }

    static func isCompleteEmail(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        guard email?.firstMatch(in: value, range: range)?.range == range,
              let local = value.split(separator: "@").first else { return false }
        return local.count <= 64
    }

    private static func overlaps(_ range: NSRange, _ ranges: [NSRange]) -> Bool {
        ranges.contains { NSIntersectionRange($0, range).length > 0 }
    }

    private static func expression(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern)
    }

    private static func isJWTHeader(_ encoded: Substring) -> Bool {
        var base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let algorithm = object["alg"] as? String else { return false }
        return !algorithm.isEmpty
    }

    private static func isPhone(_ value: Substring, after prefix: Substring, before suffix: Substring) -> Bool {
        let digits = value.filter(\.isNumber)
        guard (7...15).contains(digits.count), Set(digits).count > 1,
              !value.contains(":"), prefix.last?.isNumber != true, suffix.first?.isNumber != true,
              suffix.first?.isLetter != true else { return false }
        let context = String(prefix.suffix(40))
        let range = NSRange(context.startIndex..., in: context)
        if nonPhoneContext?.firstMatch(in: context, range: range) != nil { return false }
        if value.hasPrefix("+") || value.hasPrefix("00") { return true }
        if hasPhoneLabel(prefix) { return true }
        let groups = value.split(whereSeparator: { !$0.isNumber })
        return groups.count >= 2 && (digits.count >= 9 || groups.count >= 3)
    }

    private static func hasPhoneLabel(_ prefix: Substring) -> Bool {
        let context = String(prefix.suffix(40))
        return phoneContext?.firstMatch(in: context, range: NSRange(context.startIndex..., in: context)) != nil
    }
}

struct ScreenshotRedactionTile {
    let columns: Range<Int>
    let rows: Range<Int>

    static func make(width: Int, height: Int, pixelBudget: Int = 3_145_728, overlap: Int = 96) -> [Self] {
        guard width > 0, height > 0, pixelBudget > 0 else { return [] }
        if width <= pixelBudget / height {
            return [.init(columns: 0..<width, rows: 0..<height)]
        }
        let tileWidth = min(width, max(1, pixelBudget / 768))
        let tileHeight = min(1_280, max(1, pixelBudget / tileWidth))
        func ranges(length: Int, size: Int) -> [Range<Int>] {
            let step = size - min(overlap, size / 3)
            var result: [Range<Int>] = []
            var start = 0
            while start < length {
                let end = min(start + size, length)
                result.append(start..<end)
                if end == length { break }
                start += step
            }
            return result
        }
        let columns = ranges(length: width, size: tileWidth)
        return ranges(length: height, size: tileHeight).flatMap { rows in
            columns.map { Self(columns: $0, rows: rows) }
        }
    }

    func pixelBox(_ box: CGRect, imageHeight: Int) -> CGRect {
        CGRect(x: CGFloat(columns.lowerBound) + box.minX * CGFloat(columns.count),
               y: CGFloat(imageHeight - rows.upperBound) + box.minY * CGFloat(rows.count),
               width: box.width * CGFloat(columns.count), height: box.height * CGFloat(rows.count))
    }

    static func documentBox(_ box: CGRect, pixels: CGSize, points: CGSize) -> CGRect {
        let padding = max(2, min(8, box.height * 0.12))
        let covered = box.insetBy(dx: -padding, dy: -padding).integral.intersection(CGRect(origin: .zero, size: pixels))
        guard !covered.isEmpty else { return .zero }
        return covered.applying(CGAffineTransform(scaleX: points.width / pixels.width, y: points.height / pixels.height))
    }

    static func overlaps(_ first: CGRect, _ second: CGRect) -> Bool {
        coverage(of: first, by: second) >= 0.72 || coverage(of: second, by: first) >= 0.72
    }

    static func coverage(of target: CGRect, by cover: CGRect) -> CGFloat {
        let intersection = target.intersection(cover)
        guard !intersection.isEmpty else { return 0 }
        return intersection.width * intersection.height / (target.width * target.height)
    }
}

enum ScreenshotRedactionError: Error {
    case imageUnavailable
}

struct ScreenshotRedactionScanner {
    private struct TileResult: Sendable {
        var boxes: [CGRect] = []
        var privateKeyRows: [(ScreenshotRedactionRules.PrivateKeyRow, CGRect)] = []
        var fragments: [ScreenshotRedactionFragment] = []
        var lines: [CGRect] = []
    }

    @MainActor static func scan(_ image: NSImage) async throws -> [CGRect] {
        guard let source = ScreenshotBandImage.rasterSource(image, minimumPixels: 0) else {
            throw ScreenshotRedactionError.imageUnavailable
        }
        let tiles = ScreenshotRedactionTile.make(width: source.width, height: source.height)
        var result = TileResult()
        for tile in tiles {
            try Task.checkCancellation()
            let bitmap = autoreleasepool { source.bitmap(rows: tile.rows, columns: tile.columns)?.makeImage() }
            guard let bitmap else { throw ScreenshotRedactionError.imageUnavailable }
            let imageHeight = source.height
            let worker = Task.detached(priority: .userInitiated) {
                try await recognize(bitmap, tile: tile, imageHeight: imageHeight)
            }
            let found = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
            try Task.checkCancellation()
            result.boxes.append(contentsOf: found.boxes)
            result.privateKeyRows.append(contentsOf: found.privateKeyRows)
            result.fragments.append(contentsOf: found.fragments)
            result.lines.append(contentsOf: found.lines)
        }
        let pixels = CGSize(width: source.width, height: source.height)
        let pointSize = source.size
        let collected = result
        let cleanup = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let joined = try ScreenshotRedactionFragment.joinedBoxes(collected.fragments, lines: collected.lines)
            return unique(collected.boxes + privateKeyBoxes(collected.privateKeyRows) + joined).map {
                ScreenshotRedactionTile.documentBox($0, pixels: pixels, points: pointSize)
            }.filter { !$0.isEmpty }
        }
        return try await withTaskCancellationHandler {
            let boxes = try await cleanup.value
            try Task.checkCancellation()
            return boxes
        } onCancel: {
            cleanup.cancel()
        }
    }

    private static func recognize(_ bitmap: CGImage, tile: ScreenshotRedactionTile, imageHeight: Int) async throws -> TileResult {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeight = 0.001
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = false
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try autoreleasepool {
                let handler = VNImageRequestHandler(cgImage: ScreenshotImageTextRecognizer.imageForRecognition(bitmap), orientation: .up)
                try OCRPreparation.shared.track { try handler.perform([request]) }
                let rules = ScreenshotRedactionRules()
                var result = TileResult()
                for observation in request.results ?? [] {
                    try Task.checkCancellation()
                    guard let candidate = observation.topCandidates(1).first,
                          candidate.confidence >= ScreenshotRedactionRules.minimumOCRConfidence else { continue }
                    let line = observation.boundingBox
                    func pixelBox(for range: Range<String.Index>) -> CGRect {
                        let subBox = (try? candidate.boundingBox(for: range))?.boundingBox
                        let box = subBox.flatMap { $0.isEmpty || !$0.intersects(line) ? nil : $0 } ?? line
                        return tile.pixelBox(box, imageHeight: imageHeight)
                    }
                    let matches = rules.ranges(in: candidate.string, confidence: candidate.confidence)
                    result.boxes.append(contentsOf: matches.map { pixelBox(for: $0) })
                    guard candidate.confidence >= ScreenshotRedactionRules.standardOCRConfidence else { continue }
                    let pixelLine = tile.pixelBox(line, imageHeight: imageHeight)
                    result.lines.append(pixelLine)
                    for (kind, range) in ScreenshotRedactionFragment.ranges(in: candidate.string) {
                        result.fragments.append(.init(kind: kind, value: String(candidate.string[range]),
                                                      box: pixelBox(for: range), line: pixelLine))
                    }
                    if let row = rules.privateKeyRow(candidate.string) {
                        result.privateKeyRows.append((row, tile.pixelBox(line, imageHeight: imageHeight)))
                    }
                }
                return result
            }
        } onCancel: {
            request.cancel()
        }
    }

    private struct PrivateKeyBlock {
        let label: String
        let start: CGRect
        var payload: [CGRect] = []

        var last: CGRect { payload.last ?? start }

        func sharesColumn(with box: CGRect) -> Bool {
            abs(start.minX - box.minX) <= 2 * max(start.height, box.height)
        }

        func isTooFarAbove(_ box: CGRect) -> Bool {
            last.minY - box.maxY > 5 * max(start.height, last.height)
        }
    }

    static func privateKeyBoxes(_ rows: [(ScreenshotRedactionRules.PrivateKeyRow, CGRect)]) -> [CGRect] {
        var boxes: [CGRect] = []
        var active: [PrivateKeyBlock] = []
        for (row, box) in rows.sorted(by: { $0.1.midY > $1.1.midY }) {
            active.removeAll { $0.isTooFarAbove(box) }
            switch row {
            case .begin(let label):
                if active.contains(where: { $0.label == label && ScreenshotRedactionTile.overlaps($0.start, box) }) {
                    continue
                }
                active.removeAll { $0.sharesColumn(with: box) }
                active.append(PrivateKeyBlock(label: label, start: box))
            case .payload:
                guard let index = closestKeyBlock(in: active, to: box) else { continue }
                if ScreenshotRedactionTile.overlaps(active[index].last, box) { continue }
                guard active[index].payload.count < 128 else {
                    active.remove(at: index)
                    continue
                }
                active[index].payload.append(box)
            case .end(let label):
                guard let index = closestKeyBlock(in: active, to: box, matching: label) else { continue }
                let block = active.remove(at: index)
                if !block.payload.isEmpty { boxes.append(contentsOf: [block.start] + block.payload + [box]) }
            }
        }
        return boxes
    }

    private static func closestKeyBlock(in active: [PrivateKeyBlock], to box: CGRect, matching label: String? = nil) -> Int? {
        active.indices.filter { index in
            let block = active[index]
            return (label == nil || block.label == label) && block.sharesColumn(with: box)
                && (block.last.midY > box.midY || ScreenshotRedactionTile.overlaps(block.last, box))
        }.min {
            abs(active[$0].start.minX - box.minX) < abs(active[$1].start.minX - box.minX)
        }
    }

    static func unique(_ boxes: [CGRect], excluding existing: [CGRect] = []) -> [CGRect] {
        var result: [CGRect] = []
        for box in boxes {
            guard !existing.contains(where: { ScreenshotRedactionTile.coverage(of: box, by: $0) >= 0.88 }) else { continue }
            if let index = result.firstIndex(where: { ScreenshotRedactionTile.overlaps($0, box) }) {
                result[index] = result[index].union(box)
            } else {
                result.append(box)
            }
        }
        return result
    }
}
