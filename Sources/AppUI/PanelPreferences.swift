import Combine
import Foundation

@MainActor
public final class PanelPreferences: ObservableObject {
    static let cardPreviewFontSizes = 11...18
    private static let cardPreviewFontSizeKey = "cardPreviewFontSize"
    @Published var cardPreviewFontSize: Int {
        didSet { UserDefaults.standard.set(cardPreviewFontSize, forKey: Self.cardPreviewFontSizeKey) }
    }
    @Published var panelAppearance = PanelAppearance() {
        didSet { panelAppearance.save() }
    }

    init() {
        let defaults = UserDefaults.standard
        let fontSize = defaults.integer(forKey: Self.cardPreviewFontSizeKey)
        cardPreviewFontSize = Self.cardPreviewFontSizes.contains(fontSize) ? fontSize : 13
    }
}
