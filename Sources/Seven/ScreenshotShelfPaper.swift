import AppKit

/// Draws the start of a copied text, or a link's page and address, on a sheet of white paper that stands in for a
/// thumbnail wherever one is shown.
@MainActor
enum ScreenshotShelfPaper {
    typealias Token = Design.ScreenshotShelf.Paper
    typealias Note = Design.ScreenshotShelf.Note

    enum Layout: Equatable {
        /// Fills a standard card's well; the card has its own caption.
        case card(CGSize)
        /// Hangs on the clothesline, with its age along the bottom.
        case hanging

        static var card: Layout { .card(Design.ScreenshotShelf.cardSize) }

        @MainActor var size: CGSize {
            switch self {
            case .card(let cardSize): ScreenshotShelfTile.wellRect(in: CGRect(origin: .zero, size: cardSize)).size
            case .hanging: Token.hangingSize
            }
        }
    }

    /// Enough characters to fill the largest resizable card so truncation uses an ellipsis rather than stopping early.
    private static let shownLength = 1200

    static func image(for entry: ScreenshotShelfStore.Entry, layout: Layout) -> NSImage {
        let body = body(of: entry)
        let footer = layout == .hanging ? footer(of: entry) : nil
        return NSImage(size: layout.size, flipped: true) { bounds in
            Token.color.setFill()
            bounds.fill()
            var area = bounds.insetBy(dx: Token.inset.width, dy: Token.inset.height)
            if layout == .hanging {
                // A note: a strip of colour along the top, then a dashed rule.
                (entry.kind == .link ? Note.linkStrip : Note.textStrip).setFill()
                CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: Note.stripHeight).fill()
                let rule = NSBezierPath()
                let y = Note.stripHeight + Token.inset.height / 2
                rule.move(to: CGPoint(x: bounds.minX + Token.inset.width, y: y))
                rule.line(to: CGPoint(x: bounds.maxX - Token.inset.width, y: y))
                rule.lineWidth = Design.ScreenshotShelf.hairline
                rule.setLineDash(Note.ruleDash, count: Note.ruleDash.count, phase: 0)
                Note.rule.setStroke()
                rule.stroke()
                area.origin.y = y + Token.inset.height / 2
                area.size.height = bounds.maxY - Token.inset.height - area.minY
            }
            if let footer {
                area.size.height = bounds.maxY - Token.footerHeight - area.minY
                let line = ceil(footer.size().height)
                let row = CGRect(x: area.minX, y: bounds.maxY - (Token.footerHeight + line) / 2, width: area.width, height: line)
                footer.draw(with: row, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
            // A line cut in half at the bottom would look torn.
            let line = ceil(Token.textFont.ascender - Token.textFont.descender + Token.textFont.leading) + Token.lineSpacing
            area.size.height = max(line, floor((area.height + Token.lineSpacing) / line) * line)
            body.draw(with: area, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return true
        }
    }

    private static func body(of entry: ScreenshotShelfStore.Entry) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = Token.lineSpacing
        let excerpt = entry.excerpt ?? ""
        guard entry.kind == .link else {
            let text = excerpt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(shownLength)
            return NSAttributedString(string: String(text), attributes: [
                .font: Token.textFont, .foregroundColor: Token.ink, .paragraphStyle: style
            ])
        }
        let addressStyle = NSMutableParagraphStyle()
        addressStyle.lineSpacing = Token.lineSpacing
        addressStyle.lineBreakMode = .byCharWrapping
        let url = URL(string: excerpt)
        let name = entry.title ?? url?.host()
        let result = NSMutableAttributedString()
        if let name {
            result.append(NSAttributedString(string: name + "\n", attributes: [
                .font: Token.titleFont, .foregroundColor: Token.ink, .paragraphStyle: style
            ]))
        }
        result.append(NSAttributedString(string: String(address(excerpt).prefix(shownLength)), attributes: [
            .font: Token.textFont, .foregroundColor: Token.linkInk, .paragraphStyle: addressStyle
        ]))
        return result
    }

    /// The address without the part every link shares.
    private static func address(_ link: String) -> String {
        guard let range = link.range(of: "://") else { return link }
        return String(link[range.upperBound...])
    }

    /// The line is the simpler view, so it leaves out the app a text came from.
    private static func footer(of entry: ScreenshotShelfStore.Entry) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: Token.footerFont, .foregroundColor: Token.footerInk, .paragraphStyle: style]
        return NSAttributedString(string: ScreenshotShelfCard.age(of: entry.date), attributes: attributes)
    }

    /// Files other than pictures and videos on the line: a white card with their icon over their name. A gone file's card is faded and without colour.
    static func fileCard(for entry: ScreenshotShelfStore.Entry, icon: NSImage, isGone: Bool) -> NSImage {
        let name = ScreenshotShelfCard.fileName(for: entry)
        return faded(isGone, size: Token.hangingSize) { bounds in
            // The card's own white, so taking the colour out leaves it white rather than grey.
            Token.color.setFill()
            bounds.fill()
            let room = CGRect(x: bounds.minX + Token.inset.width, y: bounds.minY + Token.inset.height,
                              width: bounds.width - 2 * Token.inset.width,
                              height: bounds.height - Token.inset.height - Note.fileNameHeight)
            if icon.size.width > 0, icon.size.height > 0 {
                let scale = min(room.width / icon.size.width, room.height / icon.size.height)
                let size = CGSize(width: icon.size.width * scale, height: icon.size.height * scale)
                icon.draw(in: CGRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height),
                          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                          hints: [.interpolation: NSImageInterpolation.high.rawValue])
            }
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingMiddle
            let text = NSAttributedString(string: name, attributes: [.font: Note.fileNameFont, .foregroundColor: Token.ink, .paragraphStyle: style])
            let line = ceil(text.size().height)
            text.draw(with: CGRect(x: room.minX, y: bounds.maxY - (Note.fileNameHeight + line) / 2, width: room.width, height: line),
                      options: [.usesLineFragmentOrigin])
        }
    }

    /// A copied picture or video on the line shows its thumbnail alone, like a screenshot or a recording; faded and without
    /// colour once the file is gone.
    static func mediaCover(_ cover: NSImage, isGone: Bool) -> NSImage {
        guard isGone else { return cover }
        return faded(true, size: cover.size) { cover.draw(in: $0) }
    }

    private static func faded(_ isGone: Bool, size: CGSize, draw: @escaping (CGRect) -> Void) -> NSImage {
        NSImage(size: size, flipped: true) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setAlpha(isGone ? Note.goneOpacity : 1)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            draw(bounds)
            context.endTransparencyLayer()
            if isGone {
                // Takes the colour out of what was drawn.
                NSColor.gray.setFill()
                bounds.fill(using: .saturation)
            }
            return true
        }
    }
}
