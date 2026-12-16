import CoreGraphics

/// Screenshots keep the color space they were captured in, so exported pixels equal the display's own values.
enum ScreenshotColorSpace {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? sRGB

    /// The space an 8-bit RGBA context and a PNG profile can carry for `source`. Extended-range, linear and HDR (PQ or HLG)
    /// spaces would refuse an 8-bit context, band dark tones or look washed out, so wide ones fall back to Display P3 and the rest to sRGB.
    static func output(for source: CGColorSpace?) -> CGColorSpace {
        guard let source, source.model == .rgb else { return sRGB }
        if source.supportsOutput, !CGColorSpaceUsesExtendedRange(source), !CGColorSpaceUsesITUR_2100TF(source), !isLinear(source) { return source }
        return source.isWideGamutRGB ? displayP3 : sRGB
    }

    static func output(for image: CGImage?) -> CGColorSpace { output(for: image?.colorSpace) }

    static func isSRGB(_ space: CGColorSpace) -> Bool { space.name == CGColorSpace.sRGB }

    private static func isLinear(_ space: CGColorSpace) -> Bool {
        guard let name = space.name as String? else { return false }
        return name.localizedCaseInsensitiveContains("linear")
    }
}
