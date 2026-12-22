import AppKit
import SwiftUI

/// Seven's design tokens: single source of truth for typography, spacing, corner radii, motion, and icon sizes.
/// Both the panel (AppKit) and Settings/History (SwiftUI) read from here; avoid hardcoding font sizes or durations elsewhere.
/// Principles:
/// 1. Content first, chrome recedes: source text and results use content typography; controls and timings use secondary color.
/// 2. Accent color signals interactive state (pinned, success, selected, focused); errors and warnings use semantic colors. Brand and feature icons may use distinct identity colors.
/// 3. Motion only answers "did it register?" and "did the state change?".
enum Design {
    enum Onboarding {
        static let contentSize = NSSize(width: 480, height: 440)
        static let welcomeFont = Font.system(size: 22, weight: .semibold)
        static let appIconSize: CGFloat = 96
        static let featureIconSize: CGFloat = 32
        static let featureRowHeight: CGFloat = 60
        static let permissionRowHeight: CGFloat = 66
        static let pageDot: CGFloat = 7
        // The illustrated macOS pointer keeps its black center and white rim in both appearances.
        static let pointerFill = Color.black
        static let pointerOutline = Color.white
        static let rowIconWidth: CGFloat = 22
        static let primaryLabelWidth: CGFloat = 84
    }

    /// Metrics for the permission guide popover, anchored to the authorization pane's content column.
    enum PermissionGuide {
        static let width: CGFloat = 420
        static let sidebarWidth: CGFloat = 230
        static let minimumWidth: CGFloat = 240
        static let radius: CGFloat = 18
        static let cardRadius: CGFloat = 16
        static let cardInset: CGFloat = 6
        static let headerSpacing: CGFloat = 3
        static let contentSpacing: CGFloat = 6
        static let cardHeight: CGFloat = 48
        static let iconSize: CGFloat = 32
        static let headingFont = Font.system(size: 14)
        static let actionFont = Font.system(size: 15, weight: .semibold)
        static let closeFont = Font.system(size: 15, weight: .semibold)
        static let dragLabelFont = Font.system(size: 8, weight: .light)
        static let launchDuration: TimeInterval = 0.72
        static let wiggleAngle: Double = 12
        static let wiggleStep: TimeInterval = 0.22
    }

    // MARK: Typography

    enum Text {
        /// Extra line spacing within history body paragraphs, independent of inter-view layout spacing.
        static let bodyLineSpacing: CGFloat = 4

        /// Source text, card results, and history body.
        case content
        /// Card titles and language names: same size as label with one step lighter weight so source text and results stand out.
        case title
        /// Labels requiring tactile weight, such as keycaps.
        case label
        /// Standard settings row titles and values: 13pt regular, without inheriting label's semibold weight.
        case settingsRow
        /// Dictionary section headers, errors, and action hints.
        case body
        /// Dictionary auxiliary metadata: 12pt medium.
        case dictionaryAuxiliary
        /// Bilingual example sentence body: 14pt regular.
        case dictionaryExample
        /// Metadata captions such as latency, character count, examples, and tags.
        case note
        /// Tabular-aligned numbers: latency and character count.
        case noteDigits
        case bodyDigits
        /// Monospaced text such as diagnostic logs.
        case code
        /// Dictionary headword.
        case headword
        case sectionTitle
        case settingsPageTitle

        var size: CGFloat {
            switch self {
            case .content: return 16
            case .dictionaryExample: return 14
            case .settingsPageTitle: return 15
            case .title, .label, .settingsRow: return 13
            case .body, .bodyDigits, .dictionaryAuxiliary: return 12
            case .note, .noteDigits, .code: return 11
            case .headword: return 20
            case .sectionTitle: return 17
            }
        }

        var weight: NSFont.Weight {
            switch self {
            case .title, .dictionaryAuxiliary: return .medium
            case .label, .headword, .sectionTitle: return .semibold
            case .settingsPageTitle: return .bold
            case .bodyDigits: return .medium
            default: return .regular
            }
        }

        var nsFont: NSFont {
            switch self {
            case .noteDigits, .bodyDigits: return .monospacedDigitSystemFont(ofSize: size, weight: weight)
            case .code: return .monospacedSystemFont(ofSize: size, weight: weight)
            default: return .systemFont(ofSize: size, weight: weight)
            }
        }

        var font: Font {
            switch self {
            case .noteDigits, .bodyDigits: return .system(size: size, weight: swiftUIWeight).monospacedDigit()
            case .code: return .system(size: size, weight: swiftUIWeight, design: .monospaced)
            default: return .system(size: size, weight: swiftUIWeight)
            }
        }

        private var swiftUIWeight: Font.Weight {
            switch weight {
            case .medium: return .medium
            case .semibold: return .semibold
            case .bold: return .bold
            default: return .regular
            }
        }
    }

    // MARK: Layout: Rhythm Scale & Native Alignment

    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        /// Horizontal inset inside containers: text in input fields, cards, and banners starts here along a shared leading edge.
        static let blockInset: CGFloat = m
        /// Trailing margin for icon buttons inside containers; buttons include ~5 pt internal padding, matching blockInset visually.
        static let iconButtonEdge: CGFloat = s
    }

    /// Alignment metrics matching native macOS forms (not snapped to the rhythm scale); shared by Settings and History.
    enum Layout {
        static let dividerWidth: CGFloat = 1
        static let pageInset: CGFloat = 20
        static let cardInset: CGFloat = 10
    }

    enum History {
        static let windowSize = NSSize(width: 860, height: 600)
        static let minimumSize = NSSize(width: 720, height: 500)
        static let sidebarMinimum: CGFloat = 220
        static let sidebarIdeal: CGFloat = 250
        static let sidebarMaximum: CGFloat = 320
    }

    /// Dictionary phonetic row: reserves clickable area for the native audio button and keeps alignment after wrapping.
    enum Dictionary {
        static let pronunciationButtonSize: CGFloat = 26
        static let pronunciationIndent = Space.xl
    }

    /// Settings layout; service pane outer margins align with the actual card edges of a native grouped Form.
    enum ShortcutRecorder {
        static let width:CGFloat=280
        static let keycapsHeight:CGFloat=34
        static let shakeDistance:CGFloat=6
    }

    enum Settings {
        static let toolbarKeyWidth: CGFloat = 100

        /// Swatch icon size in the native theme menu.
        static let themeSwatchWidth: CGFloat = 24
        static let themeSwatchHeight: CGFloat = 16
        static let themeSwatchButtonGap: CGFloat = 4
        /// Translation panel thumbnail in each color mode tile, and the ring marking the selected tile.
        static let appearanceTileSize = CGSize(width: 80, height: 50)
        static let appearanceTileRing: CGFloat = 3

        /// Compact native list row height matching macOS Preferred Languages.
        static let commonLanguageRowHeight: CGFloat = 24
        static let commonLanguageDescriptionHeight: CGFloat = 36
        static let commonLanguageActionsHeight: CGFloat = 28
        static let languageAdditionWidth: CGFloat = 516
        static let languageAdditionHeight: CGFloat = 400
        /// Matches margins, section spacing, and plain list text indentation of the system Add Preferred Language sheet.
        static let languageAdditionInset: CGFloat = 20
        static let languageAdditionHeaderSpacing: CGFloat = 8
        /// Symmetric vertical padding around action buttons.
        static let languageAdditionActionsSpacing: CGFloat = 14
        static let languageAdditionRowInset: CGFloat = 14
        static let languageAdditionButtonLabelWidth: CGFloat = 46
        static let languageSearchWidth: CGFloat = 160
        /// Localized language name column starts at 40% of list width.
        static let commonLanguageNativeColumnRatio: CGFloat = 0.4
        /// Horizontal row inset inside native grouped Form cards.
        static let commonLanguageCardInset = Layout.cardInset
        static let pageHorizontalInset = Layout.pageInset
        /// Unified toolbar already adds 8pt padding outside navigation items.
        static let toolbarTitleLeadingPadding = pageHorizontalInset - Space.s
        /// Preserves the 4pt top inset of grouped Form.
        static let formTopMarginAdjustment = -Space.l
        static let providerGridWidth: CGFloat = 320
        static let secondaryListWidth: CGFloat = 220
        static let secondaryRowHeight: CGFloat = 32
        static let listActionSize: CGFloat = 48
        static let controlHeight: CGFloat = 24
        /// Prompt editor has a fixed height equal to twice the original three-line default, scrolling internally.
        static let promptEditorHeight: CGFloat = 112
        static let segmentedThumbInset: CGFloat = 1
        static let actionRowHeight: CGFloat = 28
        static var rowFont: Font { Design.Text.settingsRow.font }
        static var groupFont: Font { Design.Text.label.font }
        static var groupNSFont: NSFont { Design.Text.label.nsFont }
        static var controlFont: NSFont { NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .regular)) }
        static var controlTextFont: Font { Font(controlFont) }
        static let logMinimumHeight: CGFloat = 240
        /// App icon display size in the About pane.
        static let aboutIconSize: CGFloat = 80
        /// Align the Quick Paste badge with the visible top of the regular settings title.
        static let deliveryIconTopInset: CGFloat = 2.5
        /// Continuous rounded-square badge and inner glyph for sidebar feature icons.
        static let sidebarIconSize: CGFloat = 20
        static let sidebarIconRadius: CGFloat = 5.5
        static let sidebarIconBorderWidth: CGFloat = 0.5
        static let sidebarSymbolSize: CGFloat = 12
        /// Scale up narrower book and pin glyphs to match the visual weight of sibling symbols.
        static let sidebarLargeSymbolSize: CGFloat = 13
        static let sidebarIconShadowRadius: CGFloat = 1.2
        static let sidebarIconShadowOffset: CGFloat = 1
        static let navigationWidth: CGFloat = 180
        static let windowWidth: CGFloat = 820
        static let minimumHeight: CGFloat = 560
        static let maximumHeight: CGFloat = 900
        static let sliderWidth: CGFloat = 168
    }

    /// Visual metrics for the screenshot dimming mask and selection border.
    enum ScreenshotCapture {
        static let maskFill = NSColor.black.withAlphaComponent(0.5)
        static let borderWidth: CGFloat = 1
        static let cornerWidth: CGFloat = 3
        static let cornerMinimumSize: CGFloat = 20
        static let cornerOutside: CGFloat = 2
        static let cornerInside: CGFloat = 15
        /// Screenshot hints use a dark card with white keycaps.
        static let hintEdgeInset: CGFloat = 20
        static let hintHoverDistance: CGFloat = 12
        static let hintWidth: CGFloat = 208
        static let hintInset: CGFloat = 12
        static let hintRowHeight: CGFloat = 28
        static let hintTitleHeight: CGFloat = 20
        static let hintTitleSpacing: CGFloat = 8
        static let hintRadius: CGFloat = 12
        static let hintKeySize: CGFloat = 22
        static let hintKeyRadius: CGFloat = 5
        static let hintKeyGap: CGFloat = 12
        static let hintFill = NSColor(deviceRed: 0.10, green: 0.13, blue: 0.15, alpha: 0.88)
        static let hintBorder = NSColor.white.withAlphaComponent(0.18)
        static let hintText = NSColor.white
        static let hintKeyFill = NSColor(deviceWhite: 0.96, alpha: 1)
        static let hintKeyText = NSColor(deviceWhite: 0.12, alpha: 1)
        static let hintTitleFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
        static let hintBodyFont = NSFont.systemFont(ofSize: 12, weight: .medium)
        static let hintKeyFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    }

    /// Loupe sampling and grid dimensions for region-selection preview only.
    enum ScreenshotMagnifier {
        static let size: CGFloat = 120
        static let distance: CGFloat = 10
        static let sizeAndDistance: CGFloat = 130
        static let crosshairAxis: CGFloat = 58
        static let crosshairGapStart: CGFloat = 55
        static let crosshairGapEnd: CGFloat = 60
        static let crosshairWidth: CGFloat = 5
        static let labelLight = NSColor.white
        static let labelDark = NSColor.black
        static let sampleSide: CGFloat = 12
        static let sampleRadius: CGFloat = 6
        static let gridStep: CGFloat = 5
        static let gridOffset: CGFloat = 0.5
        static let gridColor = NSColor.gray.withAlphaComponent(0.25)
        static let outerLineWidth: CGFloat = 2
        static let centerLineWidth: CGFloat = 1
        static let centerBoxSide: CGFloat = 6.5
        static let smallFont = NSFont.systemFont(ofSize: 8)
        static let outerInset: CGFloat = 1
        static let outerSide: CGFloat = 118
        static let centerOrigin: CGFloat = 54.5
    }

    /// Full-image preview shown outside the selection during scrolling capture.
    enum ScreenshotShadow {
        static let blur:CGFloat=12
        static let offset=NSSize(width:0,height:-3)
        static let inset:CGFloat=39
        static let defaultOpacity:Double=0.25
        static func color(rgb:Int,alpha:Double)->NSColor {NSColor(srgbRed:Double((rgb>>16)&255)/255,green:Double((rgb>>8)&255)/255,blue:Double(rgb&255)/255,alpha:alpha)}
    }
    enum ScreenshotSave { static let jpegBackground = NSColor.white }

    enum ScreenshotShelf {
        /// Shares the screenshot toolbar's material; corners nest: bar radius = card radius + bar inset.
        static let cardRadius = Radius.block
        static let barInset: CGFloat = 10
        static let barRadius = cardRadius + barInset
        static let cardSize = CGSize(width: 156, height: 118)
        /// Gap between the card edge and the picture well; the well's radius stays concentric with the card.
        static let wellInset: CGFloat = 4
        static let captionHeight: CGFloat = 22
        static let cardFillOpacity: CGFloat = 0.05
        static let captionInset = Space.s
        static let cardSpacing = barInset
        /// Breathing room around the row inside the scroller.
        static let ringRoom: CGFloat = 3
        static let ringWidth: CGFloat = 2
        static let hairline: CGFloat = 0.5
        static let visibleCards = 6
        /// Window gutters that hold the toolbar shadow (offset downward, so the lower gutter is deeper).
        static let shadowGutter = NSEdgeInsets(top: 6, left: 10, bottom: 13, right: 10)
        /// Visible gap between the bar and the menu bar or Dock.
        static let edgeGap = Space.s
        static let dockEdgeTolerance = Space.xl
        static let badgeSize: CGFloat = 18
        static let badgeRim: CGFloat = 1.5
        static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        static let checkSize: CGFloat = 26
        static let checkGlyphSize: CGFloat = 14
        static let checkLineWidth: CGFloat = 2
        /// Selection circle hit area grows by this much on each side so it is easy to click.
        static let badgeHitSlop = Space.xs
        /// The format in the corner of a cover, small type over a light dark scrim.
        static let mediaTagFont = NSFont.systemFont(ofSize: 9, weight: .semibold)
        static let mediaTagHeight: CGFloat = 14
        static let mediaTagPadding: CGFloat = 4
        static let mediaTagRadius: CGFloat = 4
        static let mediaTagScrimOpacity: CGFloat = 0.45
        /// Hover buttons sized to the card rather than to the editor toolbar.
        static let miniButtonSize: CGFloat = 22
        static let miniSymbolSize: CGFloat = 12
        static let miniButtonRadius: CGFloat = 5
        static let miniBarInset: CGFloat = 2
        static let miniBarMargin = Space.xs
        /// Length of the fade at a row end that has more cards beyond it.
        static let fadeLength: CGFloat = 36
        static let pageButtonMargin = Space.xs
        /// Points moved per line of a classic mouse wheel, which reports lines rather than pixels.
        static let wheelLineStep: CGFloat = 12
        static let dragThreshold = Space.xs
        /// A card sliding along the row comes off when pulled this far away from it.
        static let slideTearDistance: CGFloat = 48
        static let slideShadowBlur: CGFloat = 18
        /// Holding a sliding card this close to an end scrolls the row, by up to this much per frame.
        static let slideScrollZone: CGFloat = 40
        static let slideScrollStep: CGFloat = 9
        /// Perceived length of the bounce-free spring that brings the bar in from its edge.
        static let showDuration: TimeInterval = 0.3
        /// How far the bar travels in from its edge while it fades in; short enough to read as arriving, not sliding.
        static let showTravel: CGFloat = 24
        /// Fade-in alongside the spring, done before the spring settles.
        static let showFadeDuration: TimeInterval = 0.2
        /// Closing retreats a little toward the edge it came from while fading out, accelerating away.
        static let hideTravel: CGFloat = 14
        static let hideDuration: TimeInterval = 0.18
        /// How long the pointer rests on the trigger edge before the shelf opens.
        static let edgeDwell: Duration = .milliseconds(300)
        /// How often a paused edge watcher checks whether Seven's capture or editor has ended.
        static let busyPollInterval: TimeInterval = 0.25
        static let leaveDelay: Duration = .milliseconds(400)
        static let feedbackDelay: Duration = .milliseconds(600)
        /// Quiet time after the row stops moving before hover follows the pointer again.
        static let hoverResumeDelay: Duration = .milliseconds(150)

        /// How long a clothesline opened from a side edge waits for the pointer to reach it at the top.
        static let arrivalDelay: Duration = .seconds(2)

        /// The large view of one entry.
        enum Preview {
            /// A file other than a picture or video shows its thumbnail this large when the system gives none.
            static let fileSize = CGSize(width: 256, height: 256)
            /// A copied document or folder shown by the system, reduced to fit.
            static let documentSize = CGSize(width: 720, height: 900)
            static let radius = Space.m
            static let inset = Space.xs
            /// Room left between the preview, the shelf and the screen's edges.
            static let margin = Space.xl
            static let minimumSide: CGFloat = 2
        }

        /// The app icon at the end of a text card's caption.
        static let sourceIconSize: CGFloat = 14
        /// Copied files that are gone from where they were.
        static let goneOpacity: CGFloat = 0.4
        /// How far a copied file's icon stays in from its card's well.
        static let iconInset: CGFloat = 10

        /// A line of buttons along a bar edge: in from the bar's sides and its edge, and apart from the cards by a divider
        /// with this gap on each side.
        static let lineInset = Space.s
        static let lineEdgeInset = Space.xs
        static let lineGap: CGFloat = 6

        /// The groups on the bar's own line.
        enum Tray {
            static let tabHeight: CGFloat = 24
            static let tabPadding: CGFloat = 10
            static let tabRadius: CGFloat = 7
            static let tabSpacing: CGFloat = 2
            static let nameWidth: CGFloat = 92
            static let searchWidth: CGFloat = 140
            static let nameBorder: CGFloat = 1.5
            static let selectedFillOpacity: CGFloat = 0.12
            /// After a column's current group, which opens the list.
            static let chevronSize: CGFloat = 8
            static let chevronGap = Space.xxs
        }

        /// Copied text, shown as a sheet of white paper in every theme.
        enum Paper {
            static let color = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            static let ink = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
            static let footerInk = NSColor(srgbRed: 0.43, green: 0.43, blue: 0.45, alpha: 1)
            static let linkInk = NSColor(srgbRed: 0.13, green: 0.36, blue: 0.80, alpha: 1)
            static let textFont = NSFont.systemFont(ofSize: 11.5)
            static let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
            static let footerFont = NSFont.systemFont(ofSize: 10.5)
            static let inset = CGSize(width: 9, height: 7)
            static let lineSpacing: CGFloat = 2
            /// The picture of a text on the clothesline, footer included.
            static let hangingSize = CGSize(width: 132, height: 110)
            static let footerHeight: CGFloat = 20
            static let previewFont = NSFont.systemFont(ofSize: 14)
            static let previewWidth: CGFloat = 460
            static let previewMinimumHeight: CGFloat = 60
            static let previewInset = CGSize(width: 18, height: 16)
        }

        /// The shadow under each icon in a pile of copied files.
        static let pileShadow = CGColor(gray: 0, alpha: 0.25)

        /// Texts on the clothesline are notes: a coloured strip along the top and a dashed rule under it, the same in
        /// every theme. Copied files hang as white cards with their icon over their name.
        enum Note {
            static let textStrip = NSColor(srgbRed: 0.97, green: 0.84, blue: 0.36, alpha: 1)
            static let linkStrip = NSColor(srgbRed: 0.56, green: 0.77, blue: 0.96, alpha: 1)
            static let rule = NSColor(srgbRed: 0.85, green: 0.80, blue: 0.62, alpha: 1)
            static let stripHeight: CGFloat = 12
            static let ruleDash: [CGFloat] = [3, 2]
            static let fileNameFont = NSFont.systemFont(ofSize: 10.5)
            static let fileNameHeight: CGFloat = 22
            /// A video file's name on its film.
            static let filmInk = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9)
            /// A gone file's card is drawn at this opacity, without colour.
            static let goneOpacity: CGFloat = 0.55
        }

        /// The clothesline style: cards pegged to a line across the top of the screen.
        enum Clothesline {
            // Line
            static let lineTop: CGFloat = 13
            static let lineWidth: CGFloat = 1.5
            static let lineShadowOffset: CGFloat = 1.6
            /// How far the line hangs in the middle; wider screens get a little more so the curve still reads.
            static func sag(width: CGFloat) -> CGFloat { min(62, max(42, width * 0.036)) }
            /// The empty line's own sag; cards weigh it down further, up to the sag above.
            static let bareSag: CGFloat = 8
            /// How far one ordinary card hung in the middle would pull it, times four.
            static let loadSag: CGFloat = 70
            static let loadFollow: CGFloat = 9
            /// How far along the line a tugged card pulls it down.
            static let dipReach: CGFloat = 58
            static let lineColor = NSColor(srgbRed: 0.55, green: 0.55, blue: 0.58, alpha: 1)
            static let shadowColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.2)

            // Cards
            static let pictureWidth: CGFloat = 150
            static let pictureHeight: CGFloat = 104
            static let tallPictureHeight: CGFloat = 142
            /// The thinnest a screenshot gets; the glass still hugs it.
            static let minimumPicture: CGFloat = 2
            /// A recording stays large enough for its tag.
            static let minimumRecording = CGSize(width: 44, height: 30)
            /// Thinner cards take the pointer in an area at least this large. Under half the spacing on each side, so
            /// neighbours never compete for it.
            static let minimumGrab: CGFloat = 28
            static let cardInset = ScreenshotShelf.wellInset
            static let cardRadius = Space.m
            static let spacing: CGFloat = 20
            static let leadingInset: CGFloat = 26
            /// From the line down to the card's top edge.
            static let cardOffset: CGFloat = 7
            /// Room around a card for its shadow and peg.
            static let cardBleed: CGFloat = 28
            static let cardShadowOpacity: CGFloat = 0.22
            static let cardShadowBlur: CGFloat = 14
            static let cardShadowOffset: CGFloat = 5
            /// The card in focus comes a little closer, with a deeper shadow.
            static let liftScale: CGFloat = 0.035
            static let liftShadowOpacity: CGFloat = 0.34
            static let liftShadowBlur: CGFloat = 18
            static let liftShadowOffset: CGFloat = 8

            // Frosted glass around a screenshot, with a thin edge lit from above
            static let glassInset: CGFloat = 5
            static let glassRadius: CGFloat = 13
            static let glassEdgeColors = [
                NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.7), NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.15)
            ]
            static let glassOutlineColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.14)

            /// What stays on the line while a card is being dragged.
            static let heldOpacity: CGFloat = 0.28

            // Film edges of a recording
            static let filmInset: CGFloat = 11
            static let filmHole = CGSize(width: 5, height: 5)
            static let filmHoleSpacing: CGFloat = 10
            static let filmColor = NSColor(srgbRed: 0.14, green: 0.14, blue: 0.15, alpha: 1)
            static let filmHoleColor = NSColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 0.75)

            // Pegs keep their metal in every theme, as real ones would.
            static let pegSize = CGSize(width: 9, height: 25)
            static let pegRadius: CGFloat = 3.5
            /// Room around the peg for its shadow and its parted jaws.
            static let pegBleed: CGFloat = 8
            static let pegOpenAngle: CGFloat = 9
            /// Easier to hit than the peg is wide, but at most a third of a narrow card.
            static let pegGrabWidth: CGFloat = 20
            /// How long an opened peg stays on the line after its card dropped, and then takes to fade.
            static let pegLinger: TimeInterval = 0.3
            static let pegFade: TimeInterval = 0.25
            /// How much of the peg shows above the line.
            static let pegRise: CGFloat = 9
            static let pegSlot = CGRect(x: 2, y: 8, width: 5, height: 1.5)
            static let pegColors = [
                NSColor(srgbRed: 0.68, green: 0.68, blue: 0.71, alpha: 1), NSColor(srgbRed: 0.94, green: 0.94, blue: 0.95, alpha: 1),
                NSColor(srgbRed: 0.82, green: 0.82, blue: 0.84, alpha: 1), NSColor(srgbRed: 0.60, green: 0.60, blue: 0.62, alpha: 1)
            ]
            static let pegColorStops: [CGFloat] = [0, 0.35, 0.65, 1]
            static let pegSlotColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.4)
            static let pegEdgeColor = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.7)

            // Tag with the count and buttons; it starts at the trailing end and slides along the line
            static let tagWidth: CGFloat = 74
            /// While a group is being named in it.
            static let tagNamingWidth: CGFloat = 108
            /// The tag's center from the trailing end of the line.
            static let tagInset: CGFloat = 45
            /// Kept free of cards while the tag is inside it, so none rests behind the tag.
            static let tagZone: CGFloat = 130
            static let tagString: CGFloat = 20
            static let tagArrowSize = CGSize(width: 5, height: 2.5)
            /// The recessed slot the string goes through.
            static let tagSlotSize = CGSize(width: 16, height: 4)
            static let tagRadius = Space.m
            /// Inside the tag around its group key, count and button tray.
            static let tagPadding: CGFloat = 6
            /// The count's number; its unit stays at the note size.
            static let tagCountText = Design.Text.sectionTitle
            static let tagCountHeight: CGFloat = 30
            /// The group key's box holding the up and down arrows.
            static let tagChevronBox = CGSize(width: 13, height: 15)
            static let tagChevronRadius = Space.xs
            static let tagChevronGap: CGFloat = 3
            static let tagChevronStroke: CGFloat = 1.2
            static let tagTrayHeight: CGFloat = 29
            static let tagTrayRadius: CGFloat = 7.5
            /// Between the tray's edge and its keys, and between the two keys.
            static let tagTrayInset = Space.xxs
            static let tagKeyRadius: CGFloat = 5.5
            static let tagKeyIcon: CGFloat = 13
            /// The tag's colors under the system look, light then dark; other themes draw it from their own palette.
            static let tagPlateTop = (NSColor(srgbRed: 0.957, green: 0.961, blue: 0.969, alpha: 1),
                                      NSColor(srgbRed: 0.169, green: 0.176, blue: 0.200, alpha: 1))
            static let tagPlateBottom = (NSColor(srgbRed: 0.925, green: 0.933, blue: 0.945, alpha: 1),
                                         NSColor(srgbRed: 0.137, green: 0.145, blue: 0.165, alpha: 1))
            static let tagPlateHighlight = (NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92), NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.13))
            static let tagKeyFill = (NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), NSColor(srgbRed: 0.220, green: 0.227, blue: 0.259, alpha: 1))
            static let tagKeyStroke = (NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.11), NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.09))
            static let tagKeyShadow = (NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.10), NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.32))
            static let tagTrayFill = (NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.065), NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.32))
            static let tagChevronFill = (NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.055), NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.09))
            static let tagSlotFill = (NSColor(srgbRed: 0.43, green: 0.46, blue: 0.51, alpha: 0.42), NSColor(srgbRed: 0.03, green: 0.04, blue: 0.05, alpha: 0.78))
            /// A held key: the accent at these strengths for its fill and its ring, light then dark.
            static let tagHeldFill: (CGFloat, CGFloat) = (0.14, 0.27)
            static let tagHeldRing: (CGFloat, CGFloat) = (0.55, 0.62)
            static let tagKeyShadowBlur: CGFloat = 1.5
            /// Cards fade out over this length before the tag, and over a shorter one at the leading edge.
            static let trailingFade: CGFloat = 48
            static let leadingFade: CGFloat = 22

            // Motion
            static let swing: CGFloat = 10
            static let maximumSwing: CGFloat = 32
            /// Resting tilt of the most crooked card.
            static let tilt: CGFloat = 2
            /// Time for a swing to die down; one full swing takes about a second, so much less would not read as swinging.
            static let settleTime: CGFloat = 1.3
            static let swingStiffness: CGFloat = 43
            /// Taller cards swing more slowly than this height.
            static let referenceHeight: CGFloat = 104
            static let scrollSwing: CGFloat = 0.045
            static let scrollFollow: CGFloat = 16
            static let hoverScrollSpeed: CGFloat = 60
            /// A wheel or trackpad keeps the line for this long after its last movement, so a gap passing under the
            /// pointer does not hand the rest of the scroll to the app behind.
            static let scrollHold: TimeInterval = 0.25
            /// How far a card is pulled before it comes off the line.
            static let tearDistance: CGFloat = 22
            /// Sideways, a card starts to slide along the line this early.
            static let slideDistance: CGFloat = 8
            static let slideFollow: CGFloat = 45
            static let slideSwing: CGFloat = 1.2
            /// Holding a card this close to an end scrolls the line, at this speed in points per second.
            static let slideScrollZone: CGFloat = 60
            static let slideScrollSpeed: CGFloat = 520
            static let arrivalDrop: CGFloat = 60
            static let arrivalImpulse: CGFloat = 130
            static let releaseImpulse: CGFloat = 50
            /// How far the line sags under the tag while it is held, and how much sliding it along swings it.
            static let tagPull: CGFloat = 7
            static let tagSwing: CGFloat = 1.6
            static let nudgeImpulse: CGFloat = 60
            /// How hard a card swept by the pointer swings, as a share of a nudge's three.
            static let brushSpin: CGFloat = 1.5
            static let tearImpulse: CGFloat = 170
            static let fallDuration: TimeInterval = 0.55
            static let fallStagger: TimeInterval = 0.055
            /// Longest wait before the last of many cards starts to fall.
            static let fallStaggerLimit: TimeInterval = 0.5
            static let fallDistance: CGFloat = 320
            static let fallAngle: CGFloat = 38
            static let showDuration: TimeInterval = 0.42
            static let hideDuration: TimeInterval = 0.22
            /// How often the open line checks what is under the pointer, so gaps between cards stay clickable.
            static let pointerInterval: TimeInterval = 1.0 / 60
        }
    }

    enum ScreenshotPin {
        /// Transparent alignment padding allowing Retina pinned screenshots to nudge by a single physical pixel within integer window coordinates.
        static let drawingInset: CGFloat = 1
        static let menuHintPosition: CGFloat = 210
        static let menuFont = NSFont.menuFont(ofSize: 13)
        static let closeSize: CGFloat = 20
        static let closeSymbolSize: CGFloat = 7
        static let closeSymbolStrokeWidth: CGFloat = 1.5
        static let closeBorderWidth: CGFloat = 1
        static let closeFill = NSColor(srgbRed: 0.16, green: 0.16, blue: 0.16, alpha: 1)
        static let closeInset: CGFloat = 4
        static let textWidth: CGFloat = 480
        static let textInset: CGFloat = 20
    }

    enum ScreenshotScroll {
        static let previewWidth: CGFloat = 200
        static let previewHeight: CGFloat = 640
        /// Move inside the selection when available container height is insufficient to avoid squashing into a narrow horizontal strip.
        static let minimumPreviewSpace: CGFloat = 120
        static let minimumPreviewWidth: CGFloat = 160
        /// Tracked capture viewport indicator; drawn on the preview only, never baked into the final image.
        static let viewportLineWidth: CGFloat = 1
        static let viewportCornerWidth: CGFloat = 2
        static let viewportCornerLength: CGFloat = 8
        /// Reserves top and bottom toolbar clearance for centered editing without downscaling exported pixels.
        static let editorInset: CGFloat = 96
    }

    /// Screen recording selection, live status badge, trim bar, and in-place preview metrics.
    enum ScreenRecording {
        /// Fixed semantic recording red; preserves camera/REC meaning across light, dark, and custom themes.
        static let accent = NSColor.systemRed
        static let pausedIndicator = NSColor.systemOrange
        static let selectionDashPattern: [NSNumber] = [6, 4]
        static let selectionHandleSize: CGFloat = 10
        static let selectionHandleFill = NSColor.white
        static let recordingBorderWidth: CGFloat = 2
        static let indicatorDotSize: CGFloat = 8
        static let statusDotPulseInterval: TimeInterval = 0.75
        static let countdownFont = NSFont.monospacedDigitSystemFont(ofSize: 46, weight: .bold)
        static let countdownBadgeSize: CGFloat = 96
        static let countdownBadgeMinimumSize: CGFloat = 56
        static let countdownRingWidth: CGFloat = 3.5
        static let countdownBadgeFill = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 0.78)
        static let countdownRingTrack = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.18)
        static let countdownShadowColor = NSColor.black
        static let countdownText = NSColor.white
        static let countdownStepDuration: TimeInterval = 1.0
        static let countdownDigitPopDuration: TimeInterval = 0.22
        static let countdownReducedFadeDuration: TimeInterval = 0.16
        static func countdownDigitFont(forBadgeSize size: CGFloat) -> NSFont {
            let pointSize = max(24, (size * 0.48).rounded())
            let base = NSFont.monospacedDigitSystemFont(ofSize: pointSize, weight: .bold)
            if let descriptor = base.fontDescriptor.withDesign(.rounded),
               let rounded = NSFont(descriptor: descriptor, size: pointSize) {
                return rounded
            }
            return base
        }
        static let optionsCardWidth: CGFloat = 280
        static let optionsSurfaceRadius: CGFloat = 20
        static let optionsCardInset: CGFloat = 10
        static let optionsGroupCardSpacing: CGFloat = 10
        static let optionsGroupCardRadius: CGFloat = 10
        static let optionsGroupCardPaddingH: CGFloat = 14
        static let optionsGroupCardPaddingV: CGFloat = 10
        static let optionsGroupCardBorderOpacity: CGFloat = 0.45
        static let optionsGroupRowSpacing: CGFloat = 6
        static let optionsRowSpacing: CGFloat = 10
        static let optionsRowHeight: CGFloat = 30
        static let optionsRowIconWidth: CGFloat = 18
        static let optionsRowIconSize: CGFloat = 14
        static let optionsSwitchWidth: CGFloat = 32
        static let optionsSwitchHeight: CGFloat = 18
        static let optionsSwitchKnobInset: CGFloat = 2
        static let optionsSwitchOffTrack = NSColor(srgbRed: 0.48, green: 0.48, blue: 0.52, alpha: 0.34)
        static let optionsSwitchOffTrackDark = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22)
        static let optionsSwitchKnobFill = NSColor.white
        static let optionsSectionFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        static let optionsCaptionFont = NSFont.systemFont(ofSize: 12, weight: .regular)
        static let optionsRowFont = NSFont.systemFont(ofSize: 13, weight: .regular)
        static let confirmCardWidth: CGFloat = 236
        static let confirmCardInset: CGFloat = 14
        static let confirmButtonHeight: CGFloat = 30
        static let confirmButtonRadius: CGFloat = 8
        static let popoverArrowWidth: CGFloat = 14
        static let popoverArrowHeight: CGFloat = 7
        static let popoverAnchorGap: CGFloat = 2
        static let confirmMessageFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        static let confirmButtonFont = NSFont.systemFont(ofSize: 13, weight: .medium)
        static let audioBadgeSize = NSSize(width: 16, height: 15)
        static let timerFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        static let metadataFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        static let playBadgeSize: CGFloat = 48
        static let playBadgeSymbolSize: CGFloat = 22
        static let playBadgeFill = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.56)
        static let playBadgeForeground = NSColor.white
        static let previewVideoSize = CGSize(width: 640, height: 360)
        static let previewVideoInset = Space.m
        static let previewVideoRadius = Radius.block
        static let previewEdgeInset: CGFloat = 20
        static let previewCardRadius: CGFloat = ScreenshotEditor.toolbarRadius
        static let previewConsolePaddingH: CGFloat = 12
        static let previewHeaderHeight: CGFloat = 30
        static let previewMetadataGap = Space.xs
        static let previewConsolePaddingBottom: CGFloat = 8
        static let previewConsoleSpacing: CGFloat = 6
        static let previewActionBarHeight: CGFloat = 30
        static let previewMenuInset = Space.s
        static let trimSurfaceRadius: CGFloat = 10
        static let trimSurfaceHeight: CGFloat = 42
        static let trimBarHeight: CGFloat = 38
        static let trimTrackHeight: CGFloat = 34
        static let trimHandleWidth: CGFloat = 12
        static let trimBorderWidth: CGFloat = 2.5
        static let trimPlayheadWidth: CGFloat = 1.5
        static let trimCornerRadius: CGFloat = 6
        static let trimMetaRowHeight: CGFloat = 22
        static let trimPlayButtonSize: CGFloat = 30
        static let trimPlaySymbolSize: CGFloat = 14
        /// Filmstrip background and dimmed excluded head/tail overlay; active frame uses theme accent.
        static let trimTrackBackground = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1.0)
        static let trimDimFill = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.58)
        /// Thin red playhead inside the filmstrip rails.
        static let trimPlayheadFill = NSColor.systemRed
        static let statusSpacing: CGFloat = 6
        static let controlSpacing: CGFloat = 6
        static let previewControlsHeight: CGFloat = 40
        /// Auto-fading live recording annotations, click ripples, and keystroke HUD tokens.
        static let annotationLineWidth: CGFloat = 3.5
        static let annotationHoldSeconds: TimeInterval = 2.5
        static let annotationFadeSeconds: TimeInterval = 0.6
        static let clickRippleLeft = NSColor(srgbRed: 0.96, green: 0.26, blue: 0.24, alpha: 0.92)
        static let clickRippleRight = NSColor(srgbRed: 0.99, green: 0.65, blue: 0.12, alpha: 0.92)
        static let clickRippleLifetime: TimeInterval = 0.45
        static let clickRippleMaxRadius: CGFloat = 24
        static let cursorPressedScale: CGFloat = 0.85
        static let cursorReboundScale: CGFloat = 1.04
        static let cursorPressDuration: TimeInterval = 0.085
        static let cursorMinimumPress: TimeInterval = 0.095
        static let cursorReleaseDuration: TimeInterval = 0.19
        static let keystrokeFill = NSColor(srgbRed: 0.10, green: 0.10, blue: 0.12, alpha: 0.84)
        static let keystrokeBorder = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22)
        static let keystrokeText = NSColor.white
        static let keystrokeFont = NSFont.systemFont(ofSize: 16, weight: .semibold)
        static let keystrokeLifetime: TimeInterval = 1.25
        static let keystrokeBottomMargin: CGFloat = 24
        static let keystrokeHorizontalPadding: CGFloat = 14
        static let keystrokeVerticalPadding: CGFloat = 7
        static let keystrokeCornerRadius: CGFloat = 9
    }

    /// Local OCR result window: minimum usable dimensions for the language bar, source image comparison, and text editor.
    enum OCR {
        /// Time a failed task remains readable in the floating status overlay.
        static let failureFeedbackDuration: Duration = .seconds(5)
        static let windowSize = NSSize(width: 760, height: 560)
        static let comparisonSize = NSSize(width: 1040, height: 680)
        // Both views share the same minimum window size to fit both panes and margins without resizing the window frame on switch.
        static let minimumSize = NSSize(width: minimumPanelWidth * 2 + Design.Space.m + Design.Space.l * 2, height: 360)
        /// Shared lower bound for the image and text panes; accommodates the bottom icons and language button in the text pane.
        static let minimumPanelWidth: CGFloat = 320
        static let minimumZoom: CGFloat = 0.05
        static let maximumZoom: CGFloat = 16
        static let wheelZoomSensitivity: CGFloat = 0.04
        static let preciseZoomSensitivity: CGFloat = 0.005
        static let languageHeight: CGFloat = 32
        static let actionSize: CGFloat = 28
        static let topBarHeight: CGFloat = 32
        static let topPanelGap: CGFloat = 4
        static let bottomActionsVerticalInset = Design.Space.xs
        static let languageHorizontalInset: CGFloat = 12
        static let minimumTextHeight: CGFloat = 160
    }

    enum ScreenshotEditor {
        /// Shared appearance for the main screenshot toolbar and active tool options bar.
        static let toolbarButtonSize: CGFloat = 28
        static let toolbarSymbolSize: CGFloat = 17
        static let toolbarButtonRadius: CGFloat = 8
        static let toolbarRadius: CGFloat = 14
        static let toolbarBorderOpacity: CGFloat = 0.65
        static let toolbarShadowInset: CGFloat = 20
        static let toolbarShadowBlur: CGFloat = 9
        static let toolbarShadowOffset = CGSize(width: 0, height: -3)
        static let toolbarShadowOpacity: CGFloat = 0.16
        static let toolbarItemSpacing: CGFloat = 4
        static let toolbarBarInset: CGFloat = 6
        static let toolbarOptionsSpacing: CGFloat = 12
        static let toolbarControlHeight: CGFloat = 24
        /// Secondary options bar has a fixed height; option count only affects width.
        static let toolbarOptionsHeight: CGFloat = 40
        /// Compact width/height and aspect-ratio badge above the selection's top-left corner.
        static let sizeToolbarHeight = toolbarOptionsHeight * 0.6
        static let sizeControlHeight: CGFloat = 16
        static let sizeFieldWidth: CGFloat = 48
        static let sizeRatioMinimumWidth: CGFloat = 14
        /// Compensates for invisible trailing padding on the native menu chevron to balance visible horizontal margins.
        static let sizeRatioTrailingInset: CGFloat = 5
        static let sizeFieldRadius: CGFloat = 4
        static let sizeSymbolSize: CGFloat = 12
        static let sizeToolbarRadius: CGFloat = 7
        static let sizeSliderWidth: CGFloat = 64
        static let sizeDividerHeight: CGFloat = 12
        static let annotationNumberFontRatio: CGFloat = 0.8
        static let annotationMarkerGap: CGFloat = 12
        static let highlighterOpacity: CGFloat = 0.35
        static let highlighterRadius: CGFloat = 3
        static let highlighterTextPadding: CGFloat = 2
        /// Hollow highlighter brush cursor: white outer ring, black inner ring, transparent center.
        static let highlighterCursorWidth: CGFloat = 10
        static let highlighterCursorMinimumHeight: CGFloat = 14
        static let highlighterCursorBlackWidth: CGFloat = 2
        static let highlighterCursorWhiteWidth: CGFloat = 1
        static let toolbarSliderWidth: CGFloat = 84
        static let toolbarOptionSegmentWidth: CGFloat = 28
        static let toolbarGlyphLineWidth: CGFloat = 1.5
        static let toolbarSwatchSize: CGFloat = 18
        static let toolbarTrackHeight: CGFloat = 3
        static let valueBubbleHorizontalInset: CGFloat = 12
        static let valueBubbleVerticalInset: CGFloat = 10
        static let toolbarDividerWidth: CGFloat = 1
        static let toolbarDividerHeight: CGFloat = 24
        static let annotationLineWidth: CGFloat = 2
        static let annotationDotRatio: CGFloat = 0.22
        static let annotationNumberRatio: CGFloat = 0.525
        static let annotationTextGap: CGFloat = 12
        static let defaultFocusOpacity: CGFloat = 0.7
        static let defaultFillOpacity: CGFloat = 0.25
        static let defaultCornerRadius: CGFloat = 8
        static let maximumCornerRadius: CGFloat = 80
        static let handleSize: CGFloat = 8
        static let textSize: CGFloat = 18
        /// Default red color for image annotations.
        static let defaultStrokeColor = NSColor.red
        static func restoredColor(_ rgba: [Double]) -> NSColor {
            guard rgba.count == 4 else { return defaultStrokeColor }
            return NSColor(srgbRed: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba[3])
        }
        static func font(size: CGFloat) -> NSFont { .systemFont(ofSize: size) }
        static func serialFont(_ size: CGFloat) -> NSFont { .systemFont(ofSize: size) }
        /// Original lower opacity bound from CustomView scrollWheel:.
        static let minimumPinOpacity: CGFloat = 0.1
        /// Original DefaultPreferences sizeOfPinFillet=8.
        static let handleFill = NSColor.white
        static let highlightFill = NSColor.black
    }

    /// Reusable sliding segmented control: content stays fixed while only the selection capsule moves.
    enum Segmented {
        /// Two explicit size tiers: 24pt to align with native controls in Settings rows, and 28pt for the screenshot toolbar.
        enum Size {
            case compact, regular
            var height: CGFloat { self == .compact ? Settings.controlHeight : Segmented.height }
            var horizontalInset: CGFloat { self == .compact ? compactHorizontalInset : Segmented.horizontalInset }
            var radius: CGFloat { self == .compact ? compactRadius : Segmented.radius }
        }
        static let compactHorizontalInset: CGFloat = 8
        static let compactRadius: CGFloat = 7
        static let height: CGFloat = 28
        static let horizontalInset: CGFloat = 10
        static let thumbInset: CGFloat = 2
        static let radius: CGFloat = 9
        static let contentGap: CGFloat = 5
        static let iconSize: CGFloat = 17
        /// Background/border styling for the Aa text-style preview; glyph always uses the standard SF textformat symbol.
        static let textStyleIconSize: CGFloat = 14
        /// Each text-style segment is 38pt wide, adding 2pt of extra padding on each side over default content width.
        static let textStyleSegmentWidth: CGFloat = 38
        static let symbolBadgeInset: CGFloat = 3
        static let symbolBadgeHeight: CGFloat = 17
        static let symbolBadgeRadius: CGFloat = 4
        static let symbolBadgeLineWidth: CGFloat = 1.5
        static let font = Text.settingsRow.nsFont
    }
    enum AnnotationEditor {
        static let inset: CGFloat = 8
        static let radius: CGFloat = 10
        static let maximumAutoWidth: CGFloat = 400
        static let textMeasurementPadding: CGFloat = 2
        static let defaultWidth: CGFloat = 40
        static let minimumWidth: CGFloat = 40
        static let minimumHeight: CGFloat = 28
        static let emptyAspectRatio: CGFloat = 1.25
        static let borderWidth: CGFloat = 1.5
        static let textBorderInset: CGFloat = 3
        static let handleWidth: CGFloat = 3
        static let handleHeight: CGFloat = 12
    }

    // MARK: Corner Radius

    enum Radius {
        /// Input fields, language bar, and cards.
        static let block: CGFloat = 8
        /// Small controls and keycaps.
        static let control: CGFloat = 5
        /// Corner radius ratio for service brand icons relative to side length, matching macOS app icons.
        static let brandTileRatio: CGFloat = 0.225
    }

    /// In-place status capsule; fixed height, width adapts to the status text.
    enum ReplacementHUD {
        static let height: CGFloat = 30
        static let resultHold: TimeInterval = 1.5
        static let maximumWidth: CGFloat = 360
        static let orbSize: CGFloat = 20
        static let frameInterval: TimeInterval = 1.0 / 30
        static let shimmerDuration: TimeInterval = 1
        static let shimmerSpread: CGFloat = 0.24
        static let shimmerConcentration: CGFloat = 1.5
        static let cornerRadius: CGFloat = height / 2
        static let borderWidth: CGFloat = 0.5
    }

    /// Floating selection badge shown next to the pointer after highlighting text in another app.
    enum SelectionBubble {
        static let size: CGFloat = 26
        static let cornerRadius: CGFloat = (size * Radius.brandTileRatio).rounded()
        static let symbolPointSize: CGFloat = 13
        static let shadowGutter: CGFloat = 8
        static let shadowColor = NSColor.black
        static let shadowOpacity: Float = 0.24
        static let shadowRadius: CGFloat = 4
        static let shadowOffset = CGSize(width: 0, height: -2)
        static let screenMargin: CGFloat = 8
        static let pointerOffsetX: CGFloat = 8
        static let pointerOffsetYAbove: CGFloat = 6
        static let pointerOffsetYBelow: CGFloat = 8
        static let hoverTriggerDelay: Duration = .milliseconds(150)
        static let appearScale: CGFloat = 0.88
        static let hoverScale: CGFloat = 1.04
        static let pressedScale: CGFloat = 0.94
    }

    // MARK: Motion

    enum Motion {
        /// Icon swaps, crossfades, and press feedback.
        static let fast: TimeInterval = 0.15
        /// Expand/collapse, height changes, and rotation.
        static let standard: TimeInterval = 0.24
        /// Hold duration for success feedback.
        static let hold: TimeInterval = 1.2
        /// Delay before auto-closing the popover after recording a shortcut.
        static let settle: TimeInterval = 0.6
        /// Duration for tracking height as streamed text grows (frame-by-frame tracking, not a transition; higher values lag).
        static let follow: TimeInterval = 0.10
        /// One top-to-bottom pass of the recognition beam while image translation runs; passes repeat from the top.
        static let screenshotRecognitionSweep: TimeInterval = 1.8
        /// Pause off screen between recognition beam passes.
        static let screenshotRecognitionRest: TimeInterval = 0.35
        /// Frame interval for speaker wave animation (playback cadence, not a transition).
        static let speakerFrame: TimeInterval = 0.35

        static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    }

    // MARK: Icons

    enum Icon {
        /// Tool and card action buttons.
        static let action: CGFloat = 16
        /// Fixed hit target for card actions to preserve layout during icon or feedback changes.
        static let cardActionSize: CGFloat = 26
        /// Small icons such as disclosure chevrons.
        static let small: CGFloat = 11
        /// Up/down chevrons for pop-up menus.
        static let tiny: CGFloat = 9
        /// Empty-state illustration.
        static let hero: CGFloat = 30
        /// Service brand icon (rounded square).
        static let brand: CGFloat = 20

        /// Custom symbols bundled with Seven (`Resources/Symbols.xcassets`, compiled into the app by actool during packaging).
        /// Swap languages: right-over-left harpoons (⇌).
        static let swapLanguages = "seven.swap"

        /// Fallback system symbols used when custom symbols are unavailable (e.g. running tests without packaging).
        static let screenshotFocus = "squareshape.on.pattern.diagonalline"
        /// Mosaic uses the standard black-and-white checkerboard symbol.
        static let screenshotMosaic = "checkerboard.rectangle"
        /// SVG template asset for the six-dot drag handle.
        static let screenshotDrag = "ScreenshotDragHandle"
        /// `translate` first ships in macOS 14.4; earlier macOS 14 releases show the closest older symbol.
        private static let customFallbacks = [
            swapLanguages: "arrow.left.arrow.right", screenshotFocus: "square.on.square", "translate": "character.bubble"
        ]

        /// Resolves a symbol by name: checks system SF Symbols first, then Seven's bundled custom symbols, and finally falls back to a system symbol.
        static func symbol(_ name: String, description: String? = nil, tint: NSColor? = nil) -> NSImage? {
            let image = NSImage(systemSymbolName: name, accessibilityDescription: description)
                ?? NSImage(symbolName: name, bundle: .main, variableValue: 0)
                ?? customFallbacks[name].flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: description) }
            guard let tint, let colored = image?.withSymbolConfiguration(.init(paletteColors: [tint])) else { return image }
            // Native segmented controls re-tint template images with the system color; preserve the configured symbol palette.
            colored.isTemplate = false
            return colored
        }
    }

    enum Palette {
        /// Third-party service brand colors (hex RGB) for service icons only; do not use for Seven's own UI.
        static func brand(_ rgb: UInt32) -> NSColor { ThemePalette.rgb(rgb) }
    }

    // MARK: Opacity

    enum Opacity {
        /// Disabled controls, inactive states, and placeholder content.
        static let disabled: CGFloat = 0.4
    }

    // MARK: Keycaps

    enum Keycap {
        static let radius = Radius.control
        static let spacing = Space.xs
        static let strokeWidth: CGFloat = 1
    }
}
