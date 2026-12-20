import AppKit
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

/// Shared WCAG-calibrated source header palette used by both `ItemCardView` and `ItemEditorController`.
/// Every entry exceeds 5.7:1 against `#FFFFFF` (title), 4.6:1 against 85% white (timestamp),
/// and 7.8:1 under a 20% black pill scrim; Increase Contrast darkens further to >8.3:1.
enum CardSourcePalette {
    private static let hexes = [
        "#A63B40", "#9E4B1D", "#855D0D", "#586E1C", "#2F743A", "#127351",
        "#0E6E75", "#29639D", "#4854A8", "#6E4B98", "#8D4383", "#A13A61",
    ]

    private static let fallbackHex = "#4C5C73"

    private static let normalNSColors: [NSColor] = hexes.compactMap(NSColor.init(clipHex:))
    private static let highContrastNSColors: [NSColor] = normalNSColors.map { $0.darkened(by: 0.24) }
    private static let fallbackNormal = NSColor(clipHex: fallbackHex) ?? NSColor(srgbRed: 0.30, green: 0.36, blue: 0.45, alpha: 1)
    private static let fallbackHighContrast = fallbackNormal.darkened(by: 0.24)

    static func nsColor(forHue hue: CGFloat?, increaseContrast: Bool) -> NSColor {
        let table = increaseContrast ? highContrastNSColors : normalNSColors
        guard let hue, !table.isEmpty else {
            return increaseContrast ? fallbackHighContrast : fallbackNormal
        }
        let count = table.count
        return table[Int((hue * CGFloat(count)).rounded()) % count]
    }

    static func swiftUIColor(forHue hue: CGFloat?, increaseContrast: Bool) -> Color {
        Color(nsColor: nsColor(forHue: hue, increaseContrast: increaseContrast))
    }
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

    func makeNSView(context: Context) -> HoverCapsuleView {
        let view = HoverCapsuleView()
        view.configure(isActive: isActive, isCircle: isCircle, activeTint: activeTint)
        return view
    }

    func updateNSView(_ view: HoverCapsuleView, context: Context) {
        view.configure(isActive: isActive, isCircle: isCircle, activeTint: activeTint)
    }

    final class HoverCapsuleView: NSView {
        private var isActive = false
        private var isCircle = false
        private var activeTint: NSColor?
        private var isHovering = false { didSet { if oldValue != isHovering { updateAppearance() } } }
        private var tracking: NSTrackingArea?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.cornerCurve = .continuous
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(isActive: Bool, isCircle: Bool, activeTint: NSColor?) {
            self.isActive = isActive
            self.isCircle = isCircle
            self.activeTint = activeTint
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
                    layer?.backgroundColor = activeTint.withAlphaComponent(isHovering ? 0.24 : 0.16).cgColor
                    layer?.borderWidth = increaseContrast ? 1.0 : 0.5
                    layer?.borderColor = activeTint.withAlphaComponent(increaseContrast ? 0.65 : 0.35).cgColor
                } else if isActive {
                    layer?.backgroundColor = base.withAlphaComponent(dark ? 0.18 : 0.11).cgColor
                    layer?.borderWidth = increaseContrast ? 1.0 : 0.5
                    layer?.borderColor = base.withAlphaComponent(increaseContrast ? 0.35 : (dark ? 0.16 : 0.10)).cgColor
                } else if isHovering {
                    layer?.backgroundColor = base.withAlphaComponent(dark ? 0.10 : 0.065).cgColor
                    layer?.borderWidth = increaseContrast ? 0.75 : 0
                    layer?.borderColor = base.withAlphaComponent(0.22).cgColor
                } else {
                    layer?.backgroundColor = NSColor.clear.cgColor
                    layer?.borderWidth = 0
                    layer?.borderColor = nil
                }
            }
            CATransaction.commit()
        }
    }
}
