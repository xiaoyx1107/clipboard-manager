import AppKit
import Foundation

struct PanelAppearance {
    static let transparencyRange = 0.0...0.8
    static let systemTint = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor(white: dark ? 0.48 : 0.93, alpha: 1)
    }

    private static let colorKey = "panelBackgroundColor"
    private static let transparencyKey = "panelBackgroundTransparency"

    var color: NSColor?
    var transparency: Double

    init(defaults: UserDefaults = .standard) {
        color = defaults.data(forKey: Self.colorKey).flatMap {
            try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: $0)
        }
        let stored = defaults.object(forKey: Self.transparencyKey) as? Double ?? 0.20
        transparency = Self.transparencyRange.contains(stored) ? stored : 0.20
    }

    func save(to defaults: UserDefaults = .standard) {
        let data = color.flatMap { try? NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true) }
        defaults.set(data, forKey: Self.colorKey)
        defaults.set(transparency, forKey: Self.transparencyKey)
    }
}
