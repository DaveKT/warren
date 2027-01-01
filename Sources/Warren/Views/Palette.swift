import AppKit
import SwiftUI

/// Accent colors, drawn from the Gopher themes
/// (docs/archive/Feature_Requests.md).
enum Palette {
    /// Gopher Moss #ac7838.
    static let moss = NSColor(srgbRed: 0xAC / 255, green: 0x78 / 255, blue: 0x38 / 255, alpha: 1)

    /// Gopher Moss olive #89865b.
    static let mossOlive = NSColor(srgbRed: 0x89 / 255, green: 0x86 / 255, blue: 0x5B / 255, alpha: 1)

    /// Find matches other than the current one. Light mode keeps the subtle
    /// moss wash over the page's own text colors. In dark mode that wash
    /// stood out from the page at only 1.6:1, so it's solid moss olive with
    /// black text instead (4.5:1 against the page, 5.6:1 for the text) —
    /// see `findMatchUsesDarkText`.
    static let findMatchColor = NSColor(name: nil) { appearance in
        isDark(appearance) ? mossOlive : moss.withAlphaComponent(0.22)
    }

    /// Whether find matches get black text: yes on the solid dark-mode fill,
    /// no in light mode, where matches keep the page's text and link colors.
    static func findMatchUsesDarkText(in appearance: NSAppearance) -> Bool {
        isDark(appearance)
    }

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

/// Light or dark mode, chosen in Settings → Appearance. Auto follows macOS.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case auto, light, dark

    static let storageKey = "appearanceMode"

    /// The mode chosen in Settings, for code outside SwiftUI views.
    static var current: AppearanceMode {
        UserDefaults.standard.string(forKey: storageKey).flatMap(AppearanceMode.init(rawValue:)) ?? .auto
    }

    var id: Self { self }

    var name: String {
        switch self {
        case .auto: return "Auto"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// Switches the whole app: every window, sheet and panel inherits its
    /// appearance from the application. nil means follow macOS.
    @MainActor
    func apply() {
        switch self {
        case .auto: NSApplication.shared.appearance = nil
        case .light: NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case .dark: NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// Accent themes, chosen in Settings → Appearance. Monochrome keeps
/// Warren's standard look; the Gopher themes recolor, sparingly, the menu
/// links (and a hovered link's icon) and the active tab's fill. Link colors
/// are lightened or darkened per mode to read at 4.5:1 or better against
/// the page. Find highlights keep their own colors in every theme.
enum Theme: String, CaseIterable, Identifiable {
    case monochrome, moss, sunset, roots

    static let storageKey = "theme"

    /// The theme chosen in Settings, for code outside SwiftUI views.
    static var current: Theme {
        UserDefaults.standard.string(forKey: storageKey).flatMap(Theme.init(rawValue:)) ?? .monochrome
    }

    var id: Self { self }

    var name: String {
        switch self {
        case .monochrome: return "Monochrome"
        case .moss: return "Gopher Moss"
        case .sunset: return "Gopher Sunset"
        case .roots: return "Gopher Roots"
        }
    }

    /// The theme's five colors (docs/archive/Feature_Requests.md), for Settings.
    var swatches: [NSColor] {
        switch self {
        case .monochrome: return []
        case .moss: return [0x5D5A2F, 0x89865B, 0xAC7838, 0xCED552, 0xE9E275].map(Self.rgb)
        case .sunset: return [0x3E9CBF, 0xA7ECF2, 0xF2C43D, 0xF17C37, 0xF26D50].map(Self.rgb)
        case .roots: return [0x555559, 0xC9BCA4, 0xBB525B, 0xB8893D, 0x92B558].map(Self.rgb)
        }
    }

    /// Menu links, and the icon of the link under the pointer.
    var linkColor: NSColor {
        switch self {
        case .monochrome: return .controlAccentColor
        // #5d5a2f (7.1:1) light; #ced552 (10.5:1) dark.
        case .moss: return Self.adaptive(light: 0x5D5A2F, dark: 0xCED552)
        // #3e9cbf darkened to #307995 (4.9:1) light; #3e9cbf (5.3:1) dark.
        case .sunset: return Self.adaptive(light: 0x307995, dark: 0x3E9CBF)
        // #bb525b (4.7:1) light; lightened to #c77178 (4.8:1) dark.
        case .roots: return Self.adaptive(light: 0xBB525B, dark: 0xC77178)
        }
    }

    /// The active tab's fill: the end-of-history backdrop's hue, stronger
    /// where the backdrop's own tint would be hard to spot. Strengths are set
    /// per theme so the tab stands out about equally from a plain tab bar,
    /// 1.25:1 in light mode and 1.7:1 in dark. Moss in light mode stays at
    /// 1.11:1: its pale yellow would have to be glaring to match. Monochrome
    /// gets a neutral gray instead of the backdrop's plain page background,
    /// which would hide the tab; 1.25:1 in light mode and 1.4:1 in dark.
    var tabFill: Color {
        let light: CGFloat, dark: CGFloat
        switch self {
        case .monochrome: return Color(nsColor: Self.adaptive(light: 0xE6E6E6, dark: 0x3A3A3A))
        case .moss: (light, dark) = (0.36, 0.16)
        case .sunset: (light, dark) = (0.24, 0.30)
        case .roots: (light, dark) = (0.30, 0.26)
        }
        return Color(nsColor: NSColor(name: nil) {
            let isDark = Palette.isDark($0)
            return PickaxeBackdrop.tint(for: self, dark: isDark, strength: isDark ? dark : light) ?? .clear
        })
    }

    static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    private static func adaptive(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { Palette.isDark($0) ? rgb(dark) : rgb(light) }
    }
}
