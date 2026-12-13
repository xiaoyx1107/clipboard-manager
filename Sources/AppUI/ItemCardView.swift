import AppStorage
import QuartzCore
import SwiftUI

/// A square history card with a source header, content preview and size hint.
struct ItemCardView: View {
    let item: ClipItemDTO
    /// Read only by the ring and the multi-select mark below: moving the
    /// selection redraws those, never this card's whole body.
    let selection: SelectionModel
    let isPinned: Bool
    @ObservedObject var thumbnail: MediaSlot
    @ObservedObject var fileIcon: MediaSlot
    @ObservedObject var sourceIcon: MediaSlot
    /// Side length; cards are square.
    let side: CGFloat
    let previewFontSize: CGFloat

    static let cornerRadius: CGFloat = 14
    static let headerHeight: CGFloat = 48
    static let padding: CGFloat = 12

    var body: some View {
        ZStack(alignment: .topTrailing) {
            CardBackdrop()

            VStack(alignment: .leading, spacing: 0) {
                header

                VStack(alignment: .leading, spacing: 0) {
                    preview
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .clipped()
                    Spacer(minLength: 0)
                    Text(footerDetail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 6)
                }
                .padding(.horizontal, Self.padding)
                .padding(.top, 10)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.16), radius: 3, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
    }

    // MARK: - Header / footer

    /// Keep white labels legible even when the source icon is bright yellow or green.
    private static let sourceColors = [
        "#B04449", "#AB5524", "#906711", "#627921", "#388043", "#16805B",
        "#117A81", "#306EAC", "#515EB4", "#7954A4", "#994D8F", "#AD436B"
    ].compactMap(Color.init(hex:))

    private var headerColor: Color {
        guard let hue = sourceIcon.sourceHue else { return Color(red: 0.33, green: 0.38, blue: 0.45) }
        let count = Self.sourceColors.count
        return Self.sourceColors[Int((hue * CGFloat(count)).rounded()) % count]
    }

    private var header: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(item.type.displayName)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .help("已收藏")
                    }
                    MultiSelectMark(selection: selection, id: item.id)
                }
                Text(Self.relativeDate(item.lastUsedAt))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.96))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let icon = sourceIcon.image {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 44, height: 44)
                    .padding(.trailing, 4)
            }
        }
        .frame(height: Self.headerHeight)
        .padding(.leading, Self.padding)
        .foregroundStyle(.white)
        .background(headerColor)
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter
    }()

    /// "3 分钟前" and the like. Formatting is slow, and a card re-runs its body
    /// whenever it is recreated, so results are kept per date and minute.
    @MainActor private static var dateLabels: [String: String] = [:]

    @MainActor
    private static func relativeDate(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 1 { return "刚刚" }
        let minute = Int(Date().timeIntervalSince1970 / 60)
        let key = "\(date.timeIntervalSinceReferenceDate)-\(minute)"
        if let label = dateLabels[key] { return label }
        let label = relativeFormatter.localizedString(for: date, relativeTo: Date())
        if dateLabels.count > 4000 { dateLabels.removeAll(keepingCapacity: true) }
        dateLabels[key] = label
        return label
    }

    /// Bottom-centre hint: character count for text, similar hints otherwise.
    private var footerDetail: String {
        switch item.type {
        case .text, .richText:
            return "\((item.plainText ?? item.previewText).count) 个字符"
        case .link:
            return "链接"
        case .image:
            return item.previewText
        case .color:
            let hex = item.previewText.trimmingCharacters(in: .whitespacesAndNewlines)
            return "RGB " + rgbText(of: hex)
        case .fileURL:
            let paths = (item.plainText ?? "").split(separator: "\n")
            return paths.count > 1 ? "\(paths.count) 个项目" : "文件"
        }
    }

    // MARK: - Preview

    @ViewBuilder
    private var preview: some View {
        switch item.type {
        case .image:
            if let image = thumbnail.image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: min(side * 0.8, image.size.width), maxHeight: min(side * 0.64, image.size.height))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 34))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .color:
            colorPreview
        case .link:
            linkPreview
        case .fileURL:
            filePreview
        default:
            textPreview
        }
    }

    /// Text is cut to the lines that can show. Without the limit a long clip
    /// would be laid out in full, line after line, only to be clipped, which
    /// is most of the cost of bringing a row of cards on screen.
    private var textPreview: some View {
        let lines = max(1, Int((side - Self.headerHeight - 30) / (previewFontSize * 1.3)))
        return Text(item.previewText)
            .font(.system(size: previewFontSize))
            .lineLimit(lines)
            .multilineTextAlignment(.leading)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var linkPreview: some View {
        let url = item.plainText ?? item.previewText
        let host = URL(string: url)?.host ?? url
        return VStack(alignment: .leading, spacing: 6) {
            Text(host)
                .font(.system(size: previewFontSize, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Text(url)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(6)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filePreview: some View {
        let paths = (item.plainText ?? "").split(separator: "\n").map(String.init)
        let folder = (paths.first ?? item.previewText) as NSString
        return HStack(alignment: .top, spacing: 10) {
            if let icon = fileIcon.image {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 44, height: 44)
            } else {
                Image(systemName: "doc")
                    .font(.system(size: 34))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.previewText)
                    .font(.system(size: previewFontSize, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if paths.count > 1 {
                    Text("共 \(paths.count) 项")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    Text((folder.deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.head)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var colorPreview: some View {
        let hex = item.previewText.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(hex: hex) ?? .gray)
                .frame(minHeight: 44, maxHeight: 90)
                .frame(maxWidth: .infinity)
            Text(hex)
                .font(.system(size: previewFontSize, design: .monospaced).weight(.medium))
                .foregroundStyle(.primary)
        }
    }

    private func rgbText(of hex: String) -> String {
        guard let value = UInt64(hex.dropFirst(), radix: 16) else { return "—" }
        let r = Int((value >> 16) & 0xFF), g = Int((value >> 8) & 0xFF), b = Int(value & 0xFF)
        return "\(r), \(g), \(b)"
    }
}

private extension Color {
    init?(hex: String) {
        var value = hex
        guard value.hasPrefix("#") else { return nil }
        value.removeFirst()
        guard [3, 6, 8].contains(value.count),
              let number = UInt64(value, radix: 16) else { return nil }
        let r, g, b, a: Double
        switch value.count {
        case 3:
            r = Double((number >> 8) & 0xF) / 15
            g = Double((number >> 4) & 0xF) / 15
            b = Double(number & 0xF) / 15
            a = 1
        case 6:
            r = Double((number >> 16) & 0xFF) / 255
            g = Double((number >> 8) & 0xFF) / 255
            b = Double(number & 0xFF) / 255
            a = 1
        default:
            r = Double((number >> 24) & 0xFF) / 255
            g = Double((number >> 16) & 0xFF) / 255
            b = Double((number >> 8) & 0xFF) / 255
            a = Double(number & 0xFF) / 255
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}

/// Check mark shown while the card is part of a multi-selection. Observes the
/// selection itself, so nothing larger than the mark redraws when it moves.
struct MultiSelectMark: View {
    @ObservedObject var selection: SelectionModel
    let id: UUID

    var body: some View {
        if selection.isMulti(id) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13))
        }
    }
}

/// Keep hover feedback local so moving the pointer never refreshes the strip.
private struct CardBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> CardBackdropView { CardBackdropView() }
    func updateNSView(_ view: CardBackdropView, context: Context) {}

    final class CardBackdropView: NSView {
        private var isHovering = false { didSet { update() } }
        private var tracking: NSTrackingArea?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            update()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { isHovering = true }
        override func mouseExited(with event: NSEvent) { isHovering = false }
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            update()
        }

        private func update() {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let body: NSColor = dark
                ? NSColor(srgbRed: 0.15, green: 0.155, blue: 0.17, alpha: 1)
                : .white
            let highlight: NSColor = dark ? .white : .black
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.backgroundColor = isHovering
                ? body.blended(withFraction: dark ? 0.07 : 0.04, of: highlight)?.cgColor
                : body.cgColor
            CATransaction.commit()
        }
    }
}
