import AppKit

/// Draws the start of a copied text, or a link's page and address, on a sheet of white paper that stands in for a
/// thumbnail wherever one is shown.
@MainActor
enum ScreenshotShelfPaper {
    typealias Token = Design.ScreenshotShelf.Paper

    enum Layout {
        /// Fills a standard card's well; the card has its own caption.
        case card
        /// Hangs on the clothesline, with its age along the bottom.
        case hanging

        @MainActor var size: CGSize {
            switch self {
            case .card: ScreenshotShelfTile.wellRect(in: CGRect(origin: .zero, size: Design.ScreenshotShelf.cardSize)).size
            case .hanging: Token.hangingSize
            }
        }
    }

    /// More than any card can show, so a long line costs nothing.
    private static let shownLength = 400

    static func image(for entry: ScreenshotShelfStore.Entry, layout: Layout) -> NSImage {
        let body = body(of: entry)
        let footer = layout == .hanging ? footer(of: entry) : nil
        return NSImage(size: layout.size, flipped: true) { bounds in
            Token.color.setFill()
            bounds.fill()
            var area = bounds.insetBy(dx: Token.inset.width, dy: Token.inset.height)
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

    /// Files on the line: an envelope with the first page, or the pile of them, peeking out above the front pocket, and
    /// a label with the name. A gone file's envelope is faded and without colour.
    static func envelope(for entry: ScreenshotShelfStore.Entry, cover: NSImage?, isGone: Bool) -> NSImage {
        typealias Envelope = Design.ScreenshotShelf.Envelope
        let name = ScreenshotShelfCard.fileName(for: entry)
        return NSImage(size: Token.hangingSize, flipped: true) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setAlpha(isGone ? Envelope.goneOpacity : 1)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            Envelope.back.setFill()
            bounds.fill()
            let pocket = bounds.height * Envelope.pocketTop
            if let cover, cover.size.width > 0, cover.size.height > 0 {
                let room = CGRect(x: bounds.minX + Envelope.labelInset, y: Token.inset.height,
                                  width: bounds.width - 2 * Envelope.labelInset, height: bounds.height - Token.inset.height - Envelope.labelHeight)
                let scale = min(room.width / cover.size.width, room.height / cover.size.height)
                let size = CGSize(width: cover.size.width * scale, height: cover.size.height * scale)
                cover.draw(in: CGRect(x: room.midX - size.width / 2, y: room.minY, width: size.width, height: size.height),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            let front = NSBezierPath()
            front.move(to: CGPoint(x: bounds.minX, y: pocket))
            front.line(to: CGPoint(x: bounds.midX, y: pocket + Envelope.pocketDip))
            front.line(to: CGPoint(x: bounds.maxX, y: pocket))
            front.line(to: CGPoint(x: bounds.maxX, y: bounds.maxY))
            front.line(to: CGPoint(x: bounds.minX, y: bounds.maxY))
            front.close()
            Envelope.front.setFill()
            front.fill()
            Envelope.edge.setStroke()
            front.lineWidth = Design.ScreenshotShelf.hairline
            front.stroke()
            let label = CGRect(x: bounds.minX + Envelope.labelInset, y: bounds.maxY - Envelope.labelInset - Envelope.labelHeight,
                               width: bounds.width - 2 * Envelope.labelInset, height: Envelope.labelHeight)
            Envelope.label.setFill()
            NSBezierPath(roundedRect: label, xRadius: Envelope.labelRadius, yRadius: Envelope.labelRadius).fill()
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            let text = NSAttributedString(string: name, attributes: [.font: Envelope.labelFont, .foregroundColor: Envelope.ink, .paragraphStyle: style])
            let line = ceil(text.size().height)
            text.draw(with: CGRect(x: label.minX + Design.Space.xs, y: label.midY - line / 2, width: label.width - 2 * Design.Space.xs, height: line),
                      options: [.usesLineFragmentOrigin])
            context.endTransparencyLayer()
            if isGone {
                // Takes the colour out of what was drawn.
                context.setBlendMode(.saturation)
                NSColor.gray.setFill()
                bounds.fill()
            }
            return true
        }
    }
}
