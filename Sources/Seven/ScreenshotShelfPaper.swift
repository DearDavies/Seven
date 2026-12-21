import AppKit

/// Draws the start of a copied text, or a link's page and address, on a sheet of white paper that stands in for a
/// thumbnail wherever one is shown.
@MainActor
enum ScreenshotShelfPaper {
    typealias Token = Design.ScreenshotShelf.Paper

    enum Layout {
        /// Fills a standard card's well; the card has its own caption.
        case card
        /// Hangs on the clothesline, with its age and source along the bottom.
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
                let line = ceil(footer.age.size().height)
                let row = CGRect(x: area.minX, y: bounds.maxY - (Token.footerHeight + line) / 2, width: area.width, height: line)
                let age = min(ceil(footer.age.size().width), row.width)
                footer.age.draw(in: CGRect(x: row.minX, y: row.minY, width: age, height: line))
                let room = row.width - age - Design.Space.s
                if let source = footer.source, room > 0 {
                    let width = min(ceil(source.size().width), room)
                    source.draw(with: CGRect(x: row.maxX - width, y: row.minY, width: width, height: line),
                                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                }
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

    private static func footer(of entry: ScreenshotShelfStore.Entry) -> (age: NSAttributedString, source: NSAttributedString?) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: Token.footerFont, .foregroundColor: Token.footerInk, .paragraphStyle: style]
        return (NSAttributedString(string: ScreenshotShelfCard.age(of: entry.date), attributes: attributes),
                entry.source.map { NSAttributedString(string: $0, attributes: attributes) })
    }
}
