import CoreGraphics

/// CoreGraphics on macOS 14 and 15 aborts when a corner radius is negative or wider than half the rectangle,
/// so every rounded-rect path is built through these helpers, which shrink the corners to fit.
enum RoundedRectPath {
    static func radii(_ radii: CGSize, fitting rect: CGRect) -> CGSize {
        guard !rect.isNull, rect.width.isFinite, rect.height.isFinite else { return .zero }
        let width = rect.width / 2, height = rect.height / 2
        let clampedWidth = radii.width.isFinite ? max(0, min(radii.width, width)) : 0
        let clampedHeight = radii.height.isFinite ? max(0, min(radii.height, height)) : 0
        // Halving and doubling can round up by one ulp, which CoreGraphics still rejects.
        return CGSize(width: 2 * clampedWidth > rect.width ? clampedWidth.nextDown : clampedWidth,
                      height: 2 * clampedHeight > rect.height ? clampedHeight.nextDown : clampedHeight)
    }

    /// A null, infinite or non-finite rectangle yields an empty path instead of a degenerate one.
    static func make(_ rect: CGRect, cornerRadii: CGSize) -> CGPath {
        guard !rect.isNull, !rect.isInfinite, rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite else { return CGMutablePath() }
        let fitted = radii(cornerRadii, fitting: rect)
        return CGPath(roundedRect: rect, cornerWidth: fitted.width, cornerHeight: fitted.height, transform: nil)
    }

    static func make(_ rect: CGRect, cornerRadius: CGFloat) -> CGPath {
        make(rect, cornerRadii: CGSize(width: cornerRadius, height: cornerRadius))
    }
}
