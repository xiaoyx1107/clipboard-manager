import Combine
import Foundation

@MainActor
public final class PanelPreferences: ObservableObject {
    static let cardPreviewFontSizes = 11...24
    private static let cardPreviewFontSizeKey = "cardPreviewFontSize"
    private static let selectedSettingsTabKey = "selectedSettingsTab"
    private static let fetchLinkFaviconsKey = "fetchLinkFavicons"

    private let defaults: UserDefaults

    @Published var cardPreviewFontSize: Int {
        didSet { defaults.set(cardPreviewFontSize, forKey: Self.cardPreviewFontSizeKey) }
    }
    @Published var panelAppearance: PanelAppearance {
        didSet { panelAppearance.save(to: defaults) }
    }
    @Published var fetchLinkFavicons: Bool {
        didSet { defaults.set(fetchLinkFavicons, forKey: Self.fetchLinkFaviconsKey) }
    }
    @Published public var selectedSettingsTab: String {
        didSet { defaults.set(selectedSettingsTab, forKey: Self.selectedSettingsTabKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let fontSize = defaults.integer(forKey: Self.cardPreviewFontSizeKey)
        cardPreviewFontSize = Self.cardPreviewFontSizes.contains(fontSize) ? fontSize : 13
        panelAppearance = PanelAppearance(defaults: defaults)
        fetchLinkFavicons = defaults.object(forKey: Self.fetchLinkFaviconsKey) as? Bool ?? true
        selectedSettingsTab = defaults.string(forKey: Self.selectedSettingsTabKey) ?? "general"
    }
}
