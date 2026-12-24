import AppKit
import Foundation

package struct PanelAppearance: Equatable {
    package static let transparencyRange = 0.0...0.8
    package static let defaultTransparency = PanelThemeStyle.paste.defaultTransparency
    package static let systemTint = PanelThemeStyle.paste.panelTintColor

    private static let themeKey = "panelThemeStyle"
    private static let appearanceModeKey = "panelAppearanceMode"
    private static let colorKey = "panelBackgroundColor"
    private static let customTransparencyKey = "panelCustomTransparency"
    private static let legacyTransparencyKey = "panelBackgroundTransparency"

    package var theme: PanelThemeStyle
    package var appearanceMode: ThemeAppearanceMode
    /// Optional user color override. `nil` uses the active theme's curated shelf tint.
    package var color: NSColor?
    /// Optional user transparency override. `nil` uses the active theme's curated transparency.
    package var customTransparency: Double?

    package var transparency: Double {
        get { customTransparency ?? theme.defaultTransparency }
        set {
            let clamped = min(max(newValue, Self.transparencyRange.lowerBound), Self.transparencyRange.upperBound)
            customTransparency = clamped
        }
    }

    package var hasCustomOverrides: Bool {
        color != nil || customTransparency != nil
    }

    package var tint: NSColor {
        effectiveTint(
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
    }

    package func effectiveTint(reduceTransparency: Bool, increaseContrast: Bool) -> NSColor {
        let baseColor = color ?? theme.panelTintColor
        if reduceTransparency {
            return baseColor.withAlphaComponent(1.0)
        }
        let baseAlpha = 1 - transparency
        let alpha = increaseContrast ? min(1.0, baseAlpha + 0.16) : baseAlpha
        return baseColor.withAlphaComponent(alpha)
    }

    /// Resolves the panel's NSAppearance: explicit Light/Dark mode wins first; otherwise follows macOS
    /// unless a strong custom tint color dominates the shelf (preventing illegible toolbar controls).
    package var preferredAppearance: NSAppearance? {
        if let explicit = appearanceMode.nsAppearance {
            return explicit
        }
        guard let color else { return nil }
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let opacity = reduceTransparency ? 1.0 : (1 - transparency)
        guard opacity >= 0.45 else { return nil }
        return NSAppearance(named: color.wcagLuminance > 0.42 ? .aqua : .darkAqua)
    }

    package init(defaults: UserDefaults = .standard) {
        if let rawTheme = defaults.string(forKey: Self.themeKey),
           let parsedTheme = PanelThemeStyle(rawValue: rawTheme) {
            theme = parsedTheme
        } else {
            theme = .paste
        }

        if let rawMode = defaults.string(forKey: Self.appearanceModeKey),
           let parsedMode = ThemeAppearanceMode(rawValue: rawMode) {
            appearanceMode = parsedMode
        } else {
            appearanceMode = .system
        }

        color = defaults.data(forKey: Self.colorKey).flatMap {
            try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: $0)
        }

        if let stored = defaults.object(forKey: Self.customTransparencyKey) as? Double,
           Self.transparencyRange.contains(stored) {
            customTransparency = stored
        } else if let legacy = defaults.object(forKey: Self.legacyTransparencyKey) as? Double,
                  Self.transparencyRange.contains(legacy),
                  abs(legacy - 0.65) > 0.001 {
            // Preserve non-default transparency customized in older builds; let untouched defaults adopt the new theme.
            customTransparency = legacy
        } else {
            customTransparency = nil
        }
    }

    /// Switches theme cleanly and clears custom tint/transparency overrides so the new theme shines immediately.
    package mutating func selectTheme(_ newTheme: PanelThemeStyle) {
        theme = newTheme
        color = nil
        customTransparency = nil
    }

    package mutating func reset() {
        color = nil
        customTransparency = nil
    }

    package mutating func resetAll() {
        theme = .paste
        appearanceMode = .system
        color = nil
        customTransparency = nil
    }

    package func save(to defaults: UserDefaults = .standard) {
        defaults.set(theme.rawValue, forKey: Self.themeKey)
        defaults.set(appearanceMode.rawValue, forKey: Self.appearanceModeKey)
        let data = color.flatMap { try? NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true) }
        defaults.set(data, forKey: Self.colorKey)
        if let customTransparency {
            defaults.set(customTransparency, forKey: Self.customTransparencyKey)
        } else {
            defaults.removeObject(forKey: Self.customTransparencyKey)
        }
    }
}
