import AppKit

/// The end-of-history backdrop: the Home page's ⛏️ in staggered rows,
/// as black silhouettes on a pale tint of the theme's color, or white ones
/// on a deep tint in dark mode. Monochrome has no tint: its pickaxes sit on
/// the page's own background. It shows under the page when a swipe has
/// nowhere further to go (issue #7).
enum PickaxeBackdrop {
    /// Points between pickaxes, across and down; alternate rows shift by
    /// half of this.
    static let spacing: CGFloat = 104
    static let pickaxeSize: CGFloat = 40

    struct Colors {
        var pickaxe: NSColor
        var background: NSColor
    }

    /// Black pickaxes on a pale tint (light mode) or white ones on a deep
    /// tint (dark mode) of the theme's color, or on the plain page background
    /// in Monochrome.
    static func colors(for theme: Theme, dark: Bool) -> Colors {
        Colors(pickaxe: dark ? .white : .black,
               background: tint(for: theme, dark: dark, strength: dark ? 0.14 : 0.18)
                   ?? pageBackground(dark: dark))
    }

    /// The theme's color mixed into white (light mode) or near-black (dark
    /// mode); `strength` is the color's share, from 0 to 1. nil for
    /// Monochrome, which has no color.
    static func tint(for theme: Theme, dark: Bool, strength: CGFloat) -> NSColor? {
        let base: NSColor
        switch theme {
        case .monochrome: return nil
        // The palette's yellow in light mode, its brown in dark.
        case .moss: base = dark ? Palette.moss : Theme.rgb(0xE9E275)
        case .sunset: base = Theme.rgb(0x3E9CBF)
        case .roots: base = Theme.rgb(0x92B558)
        }
        let ground = dark ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.11, alpha: 1) : .white
        return base.blended(withFraction: 1 - strength, of: ground) ?? base
    }

    /// The page's background in light or dark mode, as a fixed color: the
    /// backdrop is drawn outside any view, so it can't follow the mode itself.
    private static func pageBackground(dark: Bool) -> NSColor {
        var color = NSColor.textBackgroundColor
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            color = NSColor(cgColor: NSColor.textBackgroundColor.cgColor) ?? color
        }
        return color
    }

    private struct Key: Hashable {
        var width: Int, height: Int, scale: CGFloat
        var theme: Theme, dark: Bool
    }

    @MainActor private static var cache: (key: Key, image: CGImage)?

    /// The backdrop at a size, drawn once and reused until the size, theme
    /// or light/dark mode changes.
    @MainActor
    static func image(size: CGSize, scale: CGFloat, theme: Theme, dark: Bool) -> CGImage? {
        let key = Key(width: Int(size.width.rounded(.up)), height: Int(size.height.rounded(.up)),
                      scale: scale, theme: theme, dark: dark)
        if let cache, cache.key == key { return cache.image }
        guard let image = draw(key) else { return nil }
        cache = (key, image)
        return image
    }

    private static func draw(_ key: Key) -> CGImage? {
        let colors = colors(for: key.theme, dark: key.dark)
        guard key.width > 0, key.height > 0,
              let pickaxe = silhouette(color: colors.pickaxe, scale: key.scale),
              let context = bitmapContext(width: key.width, height: key.height, scale: key.scale)
        else { return nil }

        let bounds = CGRect(x: 0, y: 0, width: key.width, height: key.height)
        context.setFillColor(colors.background.cgColor)
        context.fill(bounds)

        // Staggered rows from the top-left, like the page: every row has a
        // pickaxe each `spacing` points, every other row shifted by half.
        let size = CGSize(width: pickaxeSize, height: pickaxeSize)
        var row = 0
        var y = bounds.maxY - spacing / 4
        while y > -spacing {
            var x = (row.isMultiple(of: 2) ? spacing / 4 : spacing * 3 / 4) - spacing
            while x < bounds.maxX + spacing {
                context.draw(pickaxe, in: CGRect(x: x - size.width / 2, y: y - size.height / 2,
                                                 width: size.width, height: size.height))
                x += spacing
            }
            y -= spacing / 2
            row += 1
        }
        return context.makeImage()
    }

    /// The ⛏️ emoji's shape, filled with one flat color.
    private static func silhouette(color: NSColor, scale: CGFloat) -> CGImage? {
        let side = Int((pickaxeSize * 1.3).rounded(.up))
        guard let context = bitmapContext(width: side, height: side, scale: scale) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: side, height: side)

        // The emoji as the system draws it.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let text = NSAttributedString(string: "⛏️", attributes: [.font: NSFont.systemFont(ofSize: pickaxeSize)])
        let textSize = text.size()
        text.draw(at: CGPoint(x: (rect.width - textSize.width) / 2, y: (rect.height - textSize.height) / 2))
        NSGraphicsContext.restoreGraphicsState()

        // Fill only where the emoji is, covering its own colors and shading.
        context.setBlendMode(.sourceIn)
        context.setFillColor(color.cgColor)
        context.fill(rect)
        return context.makeImage()
    }

    /// A transparent sRGB bitmap measured in points at the given scale.
    private static func bitmapContext(width: Int, height: Int, scale: CGFloat) -> CGContext? {
        guard let context = CGContext(
            data: nil, width: Int(CGFloat(width) * scale), height: Int(CGFloat(height) * scale),
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        return context
    }
}
