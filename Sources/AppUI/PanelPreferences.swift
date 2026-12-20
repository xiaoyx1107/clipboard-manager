import Combine
import Foundation

@MainActor
public final class PanelPreferences: ObservableObject {
    static let cardPreviewFontSizes = 11...24
    private static let cardPreviewFontSizeKey = "cardPreviewFontSize"
    private static let selectedSettingsTabKey = "selectedSettingsTab"

    @Published var cardPreviewFontSize: Int {
        didSet { UserDefaults.standard.set(cardPreviewFontSize, forKey: Self.cardPreviewFontSizeKey) }
    }
    @Published var panelAppearance = PanelAppearance() {
        didSet { panelAppearance.save() }
    }
    @Published public var selectedSettingsTab: String {
        didSet { UserDefaults.standard.set(selectedSettingsTab, forKey: Self.selectedSettingsTabKey) }
    }

    init() {
        let defaults = UserDefaults.standard
        let fontSize = defaults.integer(forKey: Self.cardPreviewFontSizeKey)
        cardPreviewFontSize = Self.cardPreviewFontSizes.contains(fontSize) ? fontSize : 13
        selectedSettingsTab = defaults.string(forKey: Self.selectedSettingsTabKey) ?? "general"
    }
}
