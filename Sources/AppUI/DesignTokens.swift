import AppKit
import AppStorage
import Combine
import QuartzCore
import SwiftUI

/// Live system accessibility display preferences (Reduce Transparency, Increase Contrast, Reduce Motion).
/// Keeps both SwiftUI and AppKit surfaces synchronized with System Settings → Accessibility → Display.
@MainActor
public final class DisplayAccessibilityState: ObservableObject {
    public static let shared = DisplayAccessibilityState()

    @Published public private(set) var reduceTransparency: Bool
    @Published public private(set) var increaseContrast: Bool
    @Published public private(set) var reduceMotion: Bool

    private nonisolated(unsafe) var observer: NSObjectProtocol?

    public init() {
        reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    public func refresh() {
        let rt = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let ic = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let rm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if rt != reduceTransparency { reduceTransparency = rt }
        if ic != increaseContrast { increaseContrast = ic }
        if rm != reduceMotion { reduceMotion = rm }
    }
}

/// Shared WCAG-calibrated source header palettes used by `ItemCardView` and `ItemEditorController`.
/// Every vibrant hue passes >=4.6:1 with crisp white ink, while sunny golden-yellow headers pair with
/// deep espresso ink (>9.6:1) instead of darkening into muddy olive-brown.
enum CardSourcePalette {
    /// Vivid Paste-inspired jewel hues (also used by Liquid Glass and Minimal accent bars).
    private static let pasteHexes = [
        "#D6323B", "#C94D0C", "#F4BE1E", "#268436", "#128249", "#0C8073",
        "#0A77A8", "#1A6BE0", "#524FDB", "#7B42D6", "#AF36BD", "#D1306E",
    ]
    private static let pasteFallbackHex = "#495970"

    /// Warm botanical and mineral hues for the Paper stationery theme.
    private static let paperHexes = [
        "#B84A39", "#B55824", "#E8B63E", "#587834", "#337751", "#25756E",
        "#296C8A", "#3A6196", "#575899", "#7D4E8C", "#99467A", "#AC4260",
    ]
    private static let paperFallbackHex = "#61584F"

    /// Luminous electric hues for the Midnight studio theme.
    private static let midnightHexes = [
        "#D42C4B", "#C94A10", "#F4BE24", "#1A8442", "#0C805A", "#087D8C",
        "#0B72C4", "#2B5FE8", "#5849E8", "#823CE2", "#B630BA", "#D12A72",
    ]
    private static let midnightFallbackHex = "#414C69"

    private struct ResolvedTable {
        let normal: [NSColor]
        let highContrast: [NSColor]
        let fallbackNormal: NSColor
        let fallbackHighContrast: NSColor

        init(hexes: [String], fallbackHex: String) {
            normal = hexes.compactMap(NSColor.init(clipHex:))
            highContrast = normal.map { color in
                // Keep bright gold vivid under high contrast (already >9.6:1 with dark ink).
                color.wcagLuminance > 0.36 ? color.lightened(by: 0.06) : color.darkened(by: 0.20)
            }
            fallbackNormal = NSColor(clipHex: fallbackHex) ?? NSColor(srgbRed: 0.29, green: 0.35, blue: 0.44, alpha: 1)
            fallbackHighContrast = fallbackNormal.darkened(by: 0.20)
        }
    }

    private static let pasteTable = ResolvedTable(hexes: pasteHexes, fallbackHex: pasteFallbackHex)
    private static let paperTable = ResolvedTable(hexes: paperHexes, fallbackHex: paperFallbackHex)
    private static let midnightTable = ResolvedTable(hexes: midnightHexes, fallbackHex: midnightFallbackHex)

    private static func table(for theme: PanelThemeStyle) -> ResolvedTable {
        switch theme {
        case .paste, .liquidGlass, .minimal: return pasteTable
        case .paper: return paperTable
        case .midnight: return midnightTable
        }
    }

    static func nsColor(forHue hue: CGFloat?, theme: PanelThemeStyle = .paste, increaseContrast: Bool) -> NSColor {
        let resolved = table(for: theme)
        let colors = increaseContrast ? resolved.highContrast : resolved.normal
        guard let hue, !colors.isEmpty else {
            return increaseContrast ? resolved.fallbackHighContrast : resolved.fallbackNormal
        }
        let count = colors.count
        return colors[Int((hue * CGFloat(count)).rounded()) % count]
    }

    static func swiftUIColor(forHue hue: CGFloat?, theme: PanelThemeStyle = .paste, increaseContrast: Bool) -> Color {
        Color(nsColor: nsColor(forHue: hue, theme: theme, increaseContrast: increaseContrast))
    }

    /// Resolves a rich, consistent header hue even when an app icon is monochrome or unavailable.
    static func resolvedHue(
        sourceHue: CGFloat?,
        bundleID: String?,
        contentType: ClipContentType
    ) -> CGFloat? {
        if let sourceHue { return sourceHue }
        if let bundleID {
            if let known = knownAppHues[bundleID] { return known }
        }
        switch contentType {
        case .link: return 6.0 / 12.0      // Ocean Cyan
        case .image: return 9.0 / 12.0     // Vivid Violet
        case .color: return 11.0 / 12.0    // Berry Rose
        case .fileURL: return 7.0 / 12.0   // Paste Blue
        case .text, .richText:
            if let bundleID, !bundleID.isEmpty {
                let hash = bundleID.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
                let slots: [CGFloat] = [7, 8, 4, 5, 6, 9, 1, 11]
                return slots[abs(hash) % slots.count] / 12.0
            }
            return nil
        }
    }

    private static let knownAppHues: [String: CGFloat] = [
        "com.wiheads.paste": 1.0 / 12.0,           // Sunset Orange
        "com.apple.Preview": 0.0 / 12.0,           // Coral Red
        "com.apple.Music": 0.0 / 12.0,             // Coral Red
        "com.google.Chrome": 2.0 / 12.0,           // Paste Gold
        "com.apple.Notes": 2.0 / 12.0,             // Paste Gold
        "com.sketchapp.xcode": 2.0 / 12.0,         // Paste Gold
        "com.bohemiancoding.sketch3": 2.0 / 12.0,  // Paste Gold
        "com.tencent.xinWeChat": 4.0 / 12.0,       // Emerald Green
        "com.apple.MobileSMS": 3.0 / 12.0,         // Apple Green
        "com.apple.Safari": 6.0 / 12.0,            // Ocean Cyan
        "com.apple.finder": 7.0 / 12.0,            // Paste Blue
        "com.apple.dt.Xcode": 7.0 / 12.0,          // Paste Blue
        "com.microsoft.VSCode": 7.0 / 12.0,        // Paste Blue
        "com.apple.mail": 7.0 / 12.0,              // Paste Blue
        "com.apple.Terminal": 8.0 / 12.0,          // Royal Indigo
        "com.googlecode.iterm2": 8.0 / 12.0,       // Royal Indigo
        "com.mitchellh.ghostty": 8.0 / 12.0,       // Royal Indigo
        "com.figma.Desktop": 9.0 / 12.0,           // Vivid Violet
        "md.obsidian": 9.0 / 12.0,                 // Vivid Violet
        "com.tinyspeck.slackmacgap": 10.0 / 12.0,  // Orchid
    ]
}

extension NSColor {
    convenience init?(clipHex hex: String) {
        guard let rgba = HexRGBA(hex: hex) else { return nil }
        self.init(
            srgbRed: CGFloat(rgba.r) / 255,
            green: CGFloat(rgba.g) / 255,
            blue: CGFloat(rgba.b) / 255,
            alpha: CGFloat(rgba.a) / 255
        )
    }

    /// Relative WCAG 2.1 luminance in [0, 1].
    var wcagLuminance: CGFloat {
        guard let srgb = usingColorSpace(.sRGB) else { return 0.5 }
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(srgb.redComponent)
            + 0.7152 * linear(srgb.greenComponent)
            + 0.0722 * linear(srgb.blueComponent)
    }

    func darkened(by fraction: CGFloat) -> NSColor {
        guard let srgb = usingColorSpace(.sRGB) else { return self }
        let factor = max(0, min(1, 1 - fraction))
        return NSColor(
            srgbRed: srgb.redComponent * factor,
            green: srgb.greenComponent * factor,
            blue: srgb.blueComponent * factor,
            alpha: srgb.alphaComponent
        )
    }
}

/// Subtle checkerboard pattern placed beneath semi-transparent RGBA color swatches.
struct CheckerboardView: View {
    var tileSize: CGFloat = 7

    var body: some View {
        Canvas { context, size in
            let cols = Int(ceil(size.width / tileSize))
            let rows = Int(ceil(size.height / tileSize))
            for row in 0..<rows {
                for col in 0..<cols where (row + col).isMultiple(of: 2) {
                    let rect = CGRect(
                        x: CGFloat(col) * tileSize,
                        y: CGFloat(row) * tileSize,
                        width: tileSize,
                        height: tileSize
                    )
                    context.fill(Path(rect), with: .color(Color.primary.opacity(0.11)))
                }
            }
        }
        .background(Color.primary.opacity(0.03))
    }
}

/// Local AppKit hover capsule/circle backdrop for toolbar buttons and tabs.
/// Avoids SwiftUI `@State` (for CLT compatibility) and keeps hover updates isolated from view body renders.
struct HoverCapsuleBackdrop: NSViewRepresentable {
    var isActive: Bool = false
    var isCircle: Bool = false
    var activeTint: NSColor? = nil
    var theme: PanelThemeStyle = .paste

    func makeNSView(context: Context) -> HoverCapsuleView {
        let view = HoverCapsuleView()
        view.configure(isActive: isActive, isCircle: isCircle, activeTint: activeTint, theme: theme)
        return view
    }

    func updateNSView(_ view: HoverCapsuleView, context: Context) {
        view.configure(isActive: isActive, isCircle: isCircle, activeTint: activeTint, theme: theme)
    }

    final class HoverCapsuleView: NSView {
        private var isActive = false
        private var isCircle = false
        private var activeTint: NSColor?
        private var theme: PanelThemeStyle = .paste
        private var isHovering = false { didSet { if oldValue != isHovering { updateAppearance() } } }
        private var tracking: NSTrackingArea?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(isActive: Bool, isCircle: Bool, activeTint: NSColor?, theme: PanelThemeStyle) {
            self.isActive = isActive
            self.isCircle = isCircle
            self.activeTint = activeTint
            self.theme = theme
            needsLayout = true
            updateAppearance()
        }

        override func layout() {
            super.layout()
            layer?.cornerRadius = isCircle ? min(bounds.width, bounds.height) / 2 : bounds.height / 2
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self
            )
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { isHovering = true }
        override func mouseExited(with event: NSEvent) { isHovering = false }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateAppearance()
        }

        private func updateAppearance() {
            let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                let base: NSColor = dark ? .white : .black
                if let activeTint, isActive {
                    layer?.backgroundColor = activeTint.withAlphaComponent(isHovering ? 0.26 : 0.18).cgColor
                    layer?.borderWidth = increaseContrast ? 1.0 : 0.5
                    layer?.borderColor = activeTint.withAlphaComponent(increaseContrast ? 0.65 : 0.38).cgColor
                    layer?.shadowOpacity = 0
                } else if isActive {
                    let bg = theme.activePillBackground(dark: dark, increaseContrast: increaseContrast)
                    let border = theme.activePillBorder(dark: dark, increaseContrast: increaseContrast)
                    layer?.backgroundColor = bg.cgColor
                    layer?.borderWidth = increaseContrast ? 1.0 : 0.5
                    layer?.borderColor = border.cgColor
                    let shadowOpacity = dark ? theme.activePillShadowOpacity * 1.4 : theme.activePillShadowOpacity
                    layer?.shadowColor = NSColor.black.cgColor
                    layer?.shadowOpacity = shadowOpacity
                    layer?.shadowRadius = 3
                    layer?.shadowOffset = CGSize(width: 0, height: -1)
                } else if isHovering {
                    layer?.backgroundColor = base.withAlphaComponent(dark ? 0.11 : 0.065).cgColor
                    layer?.borderWidth = increaseContrast ? 0.75 : 0
                    layer?.borderColor = base.withAlphaComponent(0.22).cgColor
                    layer?.shadowOpacity = 0
                } else {
                    layer?.backgroundColor = NSColor.clear.cgColor
                    layer?.borderWidth = 0
                    layer?.borderColor = nil
                    layer?.shadowOpacity = 0
                }
            }
            CATransaction.commit()
        }
    }
}
