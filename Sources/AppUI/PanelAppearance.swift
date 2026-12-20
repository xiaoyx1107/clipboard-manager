import AppKit
import Foundation

struct PanelAppearance {
    static let transparencyRange = 0.0...0.8
    static let defaultTransparency = 0.65
    static let systemTint = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark
            ? NSColor(srgbRed: 0.065, green: 0.075, blue: 0.10, alpha: 1)
            : NSColor(srgbRed: 0.97, green: 0.98, blue: 0.99, alpha: 1)
    }

    private static let colorKey = "panelBackgroundColor"
    private static let transparencyKey = "panelBackgroundTransparency"

    var color: NSColor?
    var transparency: Double

    var tint: NSColor {
        effectiveTint(
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
    }

    func effectiveTint(reduceTransparency: Bool, increaseContrast: Bool) -> NSColor {
        if reduceTransparency {
            return (color ?? NSColor.windowBackgroundColor).withAlphaComponent(1.0)
        }
        let baseAlpha = 1 - transparency
        let alpha = increaseContrast ? min(1.0, baseAlpha + 0.18) : baseAlpha
        return (color ?? Self.systemTint).withAlphaComponent(alpha)
    }

    /// Forces a legible light or dark appearance when a custom tint dominates the panel,
    /// preventing white-on-white or black-on-black toolbar controls.
    var preferredAppearance: NSAppearance? {
        guard let color else { return nil }
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let opacity = reduceTransparency ? 1.0 : (1 - transparency)
        guard opacity >= 0.45 else { return nil }
        return NSAppearance(named: color.wcagLuminance > 0.42 ? .aqua : .darkAqua)
    }

    init(defaults: UserDefaults = .standard) {
        color = defaults.data(forKey: Self.colorKey).flatMap {
            try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: $0)
        }
        let stored = defaults.object(forKey: Self.transparencyKey) as? Double ?? Self.defaultTransparency
        transparency = Self.transparencyRange.contains(stored) ? stored : Self.defaultTransparency
    }

    mutating func reset() {
        color = nil
        transparency = Self.defaultTransparency
    }

    func save(to defaults: UserDefaults = .standard) {
        let data = color.flatMap { try? NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true) }
        defaults.set(data, forKey: Self.colorKey)
        defaults.set(transparency, forKey: Self.transparencyKey)
    }
}
