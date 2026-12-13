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
        (color ?? Self.systemTint).withAlphaComponent(1 - transparency)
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
