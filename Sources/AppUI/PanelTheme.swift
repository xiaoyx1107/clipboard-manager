import AppKit
import SwiftUI

/// Visual theme styles for the clipboard panel, cards, toolbar, and anchored preview popover.
public enum PanelThemeStyle: String, CaseIterable, Identifiable, Sendable {
    case paste
    case liquidGlass
    case minimal
    case paper
    case midnight

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .paste: return "Paste 经典"
        case .liquidGlass: return "液态玻璃"
        case .minimal: return "极简素雅"
        case .paper: return "暖纸手账"
        case .midnight: return "极客暗夜"
        }
    }

    public var subtitle: String {
        switch self {
        case .paste: return "高饱和顶栏与悬浮图标"
        case .liquidGlass: return "通透磨砂与柔和光泽"
        case .minimal: return "极细色条，聚焦内容"
        case .paper: return "温润纸感与自然色调"
        case .midnight: return "深邃霓虹与编码质感"
        }
    }

    /// How each card's top header and source app icon are composed.
    enum CardHeaderStyle: Equatable {
        /// Iconic Paste vibrant colored header band with a floating app icon straddling the seam.
        case pasteFloating
        /// Soft translucent source-tinted glass header with a clean hairline divider and inline icon.
        case frostedTint
        /// Crisp 3.5 pt colored top accent bar over a unified card canvas with an inline icon.
        case minimalAccentBar
        /// Warm artisanal header band with subtle paper sheen and inset icon.
        case editorialBand
        /// Rich jewel-gradient header with a luminous edge line and subtly floating icon.
        case midnightGradient
    }

    var headerStyle: CardHeaderStyle {
        switch self {
        case .paste: return .pasteFloating
        case .liquidGlass: return .frostedTint
        case .minimal: return .minimalAccentBar
        case .paper: return .editorialBand
        case .midnight: return .midnightGradient
        }
    }

    var panelCornerRadius: CGFloat {
        switch self {
        case .paste: return 18
        case .liquidGlass: return 22
        case .minimal: return 16
        case .paper: return 18
        case .midnight: return 18
        }
    }

    var cardCornerRadius: CGFloat {
        switch self {
        case .paste: return 15
        case .liquidGlass: return 18
        case .minimal: return 13
        case .paper: return 14
        case .midnight: return 15
        }
    }

    var headerHeight: CGFloat {
        switch self {
        case .paste: return 52
        case .liquidGlass: return 46
        case .minimal: return 44
        case .paper: return 48
        case .midnight: return 50
        }
    }

    var defaultTransparency: Double {
        switch self {
        case .paste: return 0.36
        case .liquidGlass: return 0.56
        case .minimal: return 0.26
        case .paper: return 0.20
        case .midnight: return 0.24
        }
    }

    var visualEffectMaterial: NSVisualEffectView.Material {
        switch self {
        case .paste: return .hudWindow
        case .liquidGlass: return .hudWindow
        case .minimal: return .underWindowBackground
        case .paper: return .sidebar
        case .midnight: return .hudWindow
        }
    }

    var cardSpacing: CGFloat {
        switch self {
        case .minimal: return 18
        default: return 20
        }
    }

    // MARK: - Panel surface colors

    var panelTintColor: NSColor {
        switch self {
        case .paste:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.935, green: 0.942, blue: 0.960, alpha: 1),
                dark: NSColor(srgbRed: 0.082, green: 0.086, blue: 0.105, alpha: 1)
            )
        case .liquidGlass:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.965, green: 0.975, blue: 0.992, alpha: 1),
                dark: NSColor(srgbRed: 0.095, green: 0.106, blue: 0.140, alpha: 1)
            )
        case .minimal:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.953, green: 0.955, blue: 0.965, alpha: 1),
                dark: NSColor(srgbRed: 0.086, green: 0.088, blue: 0.098, alpha: 1)
            )
        case .paper:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.945, green: 0.922, blue: 0.882, alpha: 1),
                dark: NSColor(srgbRed: 0.112, green: 0.098, blue: 0.088, alpha: 1)
            )
        case .midnight:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.910, green: 0.932, blue: 0.972, alpha: 1),
                dark: NSColor(srgbRed: 0.055, green: 0.067, blue: 0.108, alpha: 1)
            )
        }
    }

    func panelBorderColor(dark: Bool, increaseContrast: Bool) -> NSColor {
        switch self {
        case .liquidGlass:
            return dark
                ? NSColor.white.withAlphaComponent(increaseContrast ? 0.42 : 0.24)
                : NSColor.white.withAlphaComponent(increaseContrast ? 0.85 : 0.72)
        case .paper:
            return dark
                ? NSColor(srgbRed: 0.92, green: 0.84, blue: 0.74, alpha: increaseContrast ? 0.34 : 0.15)
                : NSColor(srgbRed: 0.42, green: 0.33, blue: 0.23, alpha: increaseContrast ? 0.30 : 0.14)
        case .midnight:
            return dark
                ? NSColor(srgbRed: 0.56, green: 0.64, blue: 1.0, alpha: increaseContrast ? 0.42 : 0.22)
                : NSColor(srgbRed: 0.28, green: 0.35, blue: 0.62, alpha: increaseContrast ? 0.30 : 0.14)
        case .paste, .minimal:
            return dark
                ? NSColor.white.withAlphaComponent(increaseContrast ? 0.36 : 0.14)
                : NSColor.black.withAlphaComponent(increaseContrast ? 0.28 : 0.10)
        }
    }

    // MARK: - Card surface & elevation

    func cardFillNSColor(dark: Bool, reduceTransparency: Bool = false) -> NSColor {
        switch self {
        case .paste:
            return dark
                ? NSColor(srgbRed: 0.137, green: 0.143, blue: 0.168, alpha: 1)
                : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1)
        case .liquidGlass:
            let lightAlpha: CGFloat = reduceTransparency ? 1.0 : 0.88
            let darkAlpha: CGFloat = reduceTransparency ? 1.0 : 0.80
            return dark
                ? NSColor(srgbRed: 0.155, green: 0.168, blue: 0.205, alpha: darkAlpha)
                : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: lightAlpha)
        case .minimal:
            return dark
                ? NSColor(srgbRed: 0.122, green: 0.126, blue: 0.142, alpha: 1)
                : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1)
        case .paper:
            return dark
                ? NSColor(srgbRed: 0.157, green: 0.137, blue: 0.122, alpha: 1)
                : NSColor(srgbRed: 0.992, green: 0.980, blue: 0.955, alpha: 1)
        case .midnight:
            return dark
                ? NSColor(srgbRed: 0.094, green: 0.110, blue: 0.162, alpha: 1)
                : NSColor(srgbRed: 0.984, green: 0.990, blue: 1.0, alpha: 1)
        }
    }

    func cardHoverFillNSColor(dark: Bool, reduceTransparency: Bool = false) -> NSColor {
        let base = cardFillNSColor(dark: dark, reduceTransparency: reduceTransparency)
        switch self {
        case .midnight where dark:
            return NSColor(srgbRed: 0.122, green: 0.144, blue: 0.212, alpha: 1)
        case .paper where !dark:
            return NSColor(srgbRed: 1.0, green: 0.992, blue: 0.975, alpha: 1)
        default:
            let blendTarget: NSColor = dark ? .white : .black
            return base.blended(withFraction: dark ? 0.06 : 0.025, of: blendTarget) ?? base
        }
    }

    func cardBorderColor(increaseContrast: Bool) -> Color {
        Color(nsColor: cardBorderNSColor(increaseContrast: increaseContrast))
    }

    func cardBorderNSColor(increaseContrast: Bool) -> NSColor {
        NSColor.clipDynamic(
            light: cardBorderResolved(dark: false, increaseContrast: increaseContrast),
            dark: cardBorderResolved(dark: true, increaseContrast: increaseContrast)
        )
    }

    private func cardBorderResolved(dark: Bool, increaseContrast: Bool) -> NSColor {
        switch self {
        case .paste:
            return dark
                ? NSColor.white.withAlphaComponent(increaseContrast ? 0.30 : 0.11)
                : NSColor.black.withAlphaComponent(increaseContrast ? 0.24 : 0.07)
        case .liquidGlass:
            return dark
                ? NSColor.white.withAlphaComponent(increaseContrast ? 0.36 : 0.18)
                : NSColor.white.withAlphaComponent(increaseContrast ? 0.80 : 0.65)
        case .minimal:
            return dark
                ? NSColor.white.withAlphaComponent(increaseContrast ? 0.32 : 0.11)
                : NSColor.black.withAlphaComponent(increaseContrast ? 0.26 : 0.09)
        case .paper:
            return dark
                ? NSColor(srgbRed: 0.90, green: 0.82, blue: 0.72, alpha: increaseContrast ? 0.30 : 0.12)
                : NSColor(srgbRed: 0.45, green: 0.35, blue: 0.24, alpha: increaseContrast ? 0.28 : 0.12)
        case .midnight:
            return dark
                ? NSColor(srgbRed: 0.56, green: 0.65, blue: 1.0, alpha: increaseContrast ? 0.38 : 0.18)
                : NSColor(srgbRed: 0.32, green: 0.42, blue: 0.72, alpha: increaseContrast ? 0.28 : 0.13)
        }
    }

    var cardShadowStyle: (color: Color, radius: CGFloat, y: CGFloat) {
        switch self {
        case .paste:
            return (
                Color(nsColor: .clipDynamic(
                    light: NSColor.black.withAlphaComponent(0.11),
                    dark: NSColor.black.withAlphaComponent(0.38)
                )),
                radius: 7,
                y: 3
            )
        case .liquidGlass:
            return (
                Color(nsColor: .clipDynamic(
                    light: NSColor.black.withAlphaComponent(0.08),
                    dark: NSColor.black.withAlphaComponent(0.30)
                )),
                radius: 9,
                y: 4
            )
        case .minimal:
            return (
                Color(nsColor: .clipDynamic(
                    light: NSColor.black.withAlphaComponent(0.06),
                    dark: NSColor.black.withAlphaComponent(0.24)
                )),
                radius: 4,
                y: 1.5
            )
        case .paper:
            return (
                Color(nsColor: .clipDynamic(
                    light: NSColor(srgbRed: 0.25, green: 0.18, blue: 0.10, alpha: 0.10),
                    dark: NSColor.black.withAlphaComponent(0.34)
                )),
                radius: 6,
                y: 3
            )
        case .midnight:
            return (
                Color(nsColor: .clipDynamic(
                    light: NSColor(srgbRed: 0.12, green: 0.18, blue: 0.38, alpha: 0.10),
                    dark: NSColor.black.withAlphaComponent(0.44)
                )),
                radius: 8,
                y: 4
            )
        }
    }

    // MARK: - Typography & ink

    var primaryTextNSColor: NSColor {
        switch self {
        case .paper:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.15, green: 0.12, blue: 0.10, alpha: 1),
                dark: NSColor(srgbRed: 0.955, green: 0.935, blue: 0.900, alpha: 1)
            )
        case .midnight:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.085, green: 0.105, blue: 0.165, alpha: 1),
                dark: NSColor(srgbRed: 0.945, green: 0.962, blue: 1.0, alpha: 1)
            )
        case .paste, .liquidGlass, .minimal:
            return .labelColor
        }
    }

    var secondaryTextNSColor: NSColor {
        switch self {
        case .paper:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.45, green: 0.39, blue: 0.33, alpha: 1),
                dark: NSColor(srgbRed: 0.68, green: 0.62, blue: 0.55, alpha: 1)
            )
        case .midnight:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.35, green: 0.41, blue: 0.54, alpha: 1),
                dark: NSColor(srgbRed: 0.58, green: 0.64, blue: 0.78, alpha: 1)
            )
        case .paste, .liquidGlass, .minimal:
            return .secondaryLabelColor
        }
    }

    var primaryTextColor: Color { Color(nsColor: primaryTextNSColor) }
    var secondaryTextColor: Color { Color(nsColor: secondaryTextNSColor) }

    var dividerColor: Color {
        Color(nsColor: .clipDynamic(
            light: self == .paper
                ? NSColor(srgbRed: 0.45, green: 0.36, blue: 0.26, alpha: 0.13)
                : NSColor.black.withAlphaComponent(0.08),
            dark: self == .midnight
                ? NSColor(srgbRed: 0.56, green: 0.66, blue: 1.0, alpha: 0.14)
                : NSColor.white.withAlphaComponent(0.09)
        ))
    }

    var codeBlockFill: Color {
        Color(nsColor: .clipDynamic(
            light: self == .paper
                ? NSColor(srgbRed: 0.55, green: 0.44, blue: 0.30, alpha: 0.07)
                : NSColor.black.withAlphaComponent(0.04),
            dark: self == .midnight
                ? NSColor(srgbRed: 0.05, green: 0.06, blue: 0.11, alpha: 0.60)
                : NSColor.white.withAlphaComponent(0.05)
        ))
    }

    func shortcutBadgeFill(increaseContrast: Bool) -> Color {
        Color(nsColor: .clipDynamic(
            light: self == .paper
                ? NSColor(srgbRed: 0.48, green: 0.38, blue: 0.28, alpha: increaseContrast ? 0.16 : 0.085)
                : NSColor.black.withAlphaComponent(increaseContrast ? 0.12 : 0.055),
            dark: self == .midnight
                ? NSColor(srgbRed: 0.46, green: 0.54, blue: 0.96, alpha: increaseContrast ? 0.24 : 0.14)
                : NSColor.white.withAlphaComponent(increaseContrast ? 0.18 : 0.09)
        ))
    }

    // MARK: - Selection ring & accent

    var selectionAccentColor: Color {
        Color(nsColor: selectionAccentNSColor)
    }

    var selectionAccentNSColor: NSColor {
        switch self {
        case .paste:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.0, green: 0.478, blue: 1.0, alpha: 1),
                dark: NSColor(srgbRed: 0.14, green: 0.58, blue: 1.0, alpha: 1)
            )
        case .liquidGlass:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.0, green: 0.48, blue: 1.0, alpha: 1),
                dark: NSColor(srgbRed: 0.26, green: 0.72, blue: 1.0, alpha: 1)
            )
        case .minimal:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.13, green: 0.14, blue: 0.16, alpha: 1),
                dark: NSColor(srgbRed: 0.92, green: 0.93, blue: 0.96, alpha: 1)
            )
        case .paper:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.77, green: 0.36, blue: 0.18, alpha: 1),
                dark: NSColor(srgbRed: 0.91, green: 0.55, blue: 0.34, alpha: 1)
            )
        case .midnight:
            return .clipDynamic(
                light: NSColor(srgbRed: 0.31, green: 0.28, blue: 0.90, alpha: 1),
                dark: NSColor(srgbRed: 0.44, green: 0.48, blue: 1.0, alpha: 1)
            )
        }
    }

    var selectionSecondaryAccentColor: Color {
        switch self {
        case .midnight:
            return Color(nsColor: .clipDynamic(
                light: NSColor(srgbRed: 0.04, green: 0.68, blue: 0.84, alpha: 1),
                dark: NSColor(srgbRed: 0.22, green: 0.78, blue: 0.98, alpha: 1)
            ))
        default:
            return selectionAccentColor
        }
    }

    var selectionStrokeWidth: CGFloat {
        switch self {
        case .minimal: return 2.0
        case .liquidGlass: return 2.25
        case .paste, .paper, .midnight: return 2.5
        }
    }

    var selectionGlowRadius: CGFloat {
        switch self {
        case .minimal: return 0
        case .paper: return 4
        case .paste: return 6
        case .liquidGlass: return 7
        case .midnight: return 8
        }
    }

    var selectionGlowOpacity: Double {
        switch self {
        case .minimal: return 0
        case .paper: return 0.24
        case .paste: return 0.32
        case .liquidGlass: return 0.36
        case .midnight: return 0.44
        }
    }

    // MARK: - Toolbar active pill & hover styling

    func activePillBackground(dark: Bool, increaseContrast: Bool) -> NSColor {
        switch self {
        case .paste:
            return dark
                ? NSColor(srgbRed: 0.22, green: 0.23, blue: 0.27, alpha: increaseContrast ? 0.95 : 0.88)
                : NSColor.white.withAlphaComponent(increaseContrast ? 1.0 : 0.92)
        case .liquidGlass:
            return dark
                ? NSColor.white.withAlphaComponent(increaseContrast ? 0.24 : 0.16)
                : NSColor.white.withAlphaComponent(increaseContrast ? 0.92 : 0.76)
        case .minimal:
            return dark
                ? NSColor.white.withAlphaComponent(increaseContrast ? 0.20 : 0.13)
                : NSColor.black.withAlphaComponent(increaseContrast ? 0.13 : 0.08)
        case .paper:
            return dark
                ? NSColor(srgbRed: 0.24, green: 0.20, blue: 0.17, alpha: 0.94)
                : NSColor(srgbRed: 1.0, green: 0.99, blue: 0.96, alpha: 0.95)
        case .midnight:
            return dark
                ? NSColor(srgbRed: 0.34, green: 0.38, blue: 0.86, alpha: increaseContrast ? 0.42 : 0.28)
                : NSColor(srgbRed: 0.28, green: 0.32, blue: 0.82, alpha: increaseContrast ? 0.20 : 0.13)
        }
    }

    func activePillBorder(dark: Bool, increaseContrast: Bool) -> NSColor {
        switch self {
        case .paste:
            return dark
                ? NSColor.white.withAlphaComponent(increaseContrast ? 0.36 : 0.15)
                : NSColor.black.withAlphaComponent(increaseContrast ? 0.22 : 0.08)
        case .liquidGlass:
            return dark
                ? NSColor.white.withAlphaComponent(increaseContrast ? 0.40 : 0.24)
                : NSColor.white.withAlphaComponent(increaseContrast ? 0.92 : 0.85)
        case .minimal:
            return dark
                ? NSColor.white.withAlphaComponent(increaseContrast ? 0.34 : 0.14)
                : NSColor.black.withAlphaComponent(increaseContrast ? 0.26 : 0.10)
        case .paper:
            return dark
                ? NSColor(srgbRed: 0.91, green: 0.55, blue: 0.34, alpha: increaseContrast ? 0.55 : 0.32)
                : NSColor(srgbRed: 0.77, green: 0.36, blue: 0.18, alpha: increaseContrast ? 0.45 : 0.24)
        case .midnight:
            return dark
                ? NSColor(srgbRed: 0.48, green: 0.55, blue: 1.0, alpha: increaseContrast ? 0.72 : 0.48)
                : NSColor(srgbRed: 0.31, green: 0.28, blue: 0.90, alpha: increaseContrast ? 0.50 : 0.30)
        }
    }

    var activePillShadowOpacity: Float {
        switch self {
        case .paste, .paper: return 0.12
        case .liquidGlass: return 0.08
        case .minimal, .midnight: return 0.0
        }
    }

    // MARK: - Source header color palette

    package func headerNSColor(forHue hue: CGFloat?, increaseContrast: Bool) -> NSColor {
        CardSourcePalette.nsColor(forHue: hue, theme: self, increaseContrast: increaseContrast)
    }

    func headerColor(forHue hue: CGFloat?, increaseContrast: Bool) -> Color {
        Color(nsColor: headerNSColor(forHue: hue, increaseContrast: increaseContrast))
    }

    /// Adaptive ink (primary + secondary) for text placed on a solid colored header band.
    /// Bright golden-yellow headers use deep espresso ink (>9.6:1); deeper hues use crisp white (>=4.6:1).
    package static func headerInk(on background: NSColor) -> (primary: NSColor, secondary: NSColor, isDarkInk: Bool) {
        if background.wcagLuminance > 0.36 {
            let primary = NSColor(srgbRed: 0.11, green: 0.09, blue: 0.03, alpha: 0.94)
            let secondary = NSColor(srgbRed: 0.11, green: 0.09, blue: 0.03, alpha: 0.70)
            return (primary, secondary, true)
        } else {
            let primary = NSColor.white
            let secondary = NSColor.white.withAlphaComponent(0.84)
            return (primary, secondary, false)
        }
    }
}

/// Optional Light / Dark appearance override for the panel and preview popover.
public enum ThemeAppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

extension NSColor {
    static func clipDynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    func lightened(by fraction: CGFloat) -> NSColor {
        guard let srgb = usingColorSpace(.sRGB) else { return self }
        let t = max(0, min(1, fraction))
        return NSColor(
            srgbRed: srgb.redComponent + (1 - srgb.redComponent) * t,
            green: srgb.greenComponent + (1 - srgb.greenComponent) * t,
            blue: srgb.blueComponent + (1 - srgb.blueComponent) * t,
            alpha: srgb.alphaComponent
        )
    }
}
