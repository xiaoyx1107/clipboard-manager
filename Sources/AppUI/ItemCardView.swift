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
    var shortcutIndex: Int? = nil
    var increaseContrast: Bool = false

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
                    Spacer(minLength: 4)
                    HStack(spacing: 6) {
                        Text(footerDetail)
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let shortcutIndex, (1...9).contains(shortcutIndex) {
                            Text("⌘\(shortcutIndex)")
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Color.primary.opacity(increaseContrast ? 0.14 : 0.07),
                                    in: Capsule()
                                )
                        }
                    }
                    .padding(.bottom, 7)
                }
                .padding(.horizontal, Self.padding)
                .padding(.top, 10)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(increaseContrast ? 0.28 : 0.11),
                    lineWidth: increaseContrast ? 1.0 : 0.5
                )
        )
        .shadow(color: .black.opacity(0.16), radius: 3, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("双击或按回车粘贴，按空格预览")
        .accessibilityAddTraits(.isButton)
    }

    // MARK: - Accessibility

    private var accessibilityLabel: String {
        var parts = [item.type.displayName]
        if let app = item.sourceAppName, !app.isEmpty {
            parts.append("来自 \(app)")
        }
        let summary = item.previewText
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty {
            parts.append(String(summary.prefix(80)))
        }
        parts.append(Self.relativeDate(item.lastUsedAt))
        return parts.joined(separator: "，")
    }

    private var accessibilityValue: String {
        var tags: [String] = []
        if isPinned { tags.append("已收藏") }
        if let shortcutIndex, (1...9).contains(shortcutIndex) {
            tags.append("快捷键 Command \(shortcutIndex)")
        }
        return tags.joined(separator: "，")
    }

    // MARK: - Header / footer

    private var headerColor: Color {
        CardSourcePalette.swiftUIColor(forHue: sourceIcon.sourceHue, increaseContrast: increaseContrast)
    }

    private var header: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(item.type.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .help("已收藏")
                            .accessibilityHidden(true)
                    }
                    MultiSelectMark(selection: selection, id: item.id)
                }
                Text(Self.relativeDate(item.lastUsedAt))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let icon = sourceIcon.image {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 34, height: 34)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .padding(.trailing, 8)
                    .help(item.sourceAppName ?? "")
                    .accessibilityHidden(true)
            } else if let appName = item.sourceAppName, !appName.isEmpty {
                Text(appName)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.20), in: Capsule())
                    .padding(.trailing, 8)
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

    /// Bottom-leading metadata: informative detail without repeating the header title.
    private var footerDetail: String {
        switch item.type {
        case .text, .richText:
            if let count = item.characterCount {
                return "\(count) 个字符"
            }
            if let plainText = item.plainText {
                return "\(plainText.count) 个字符"
            }
            if let bytes = item.payloadByteSize {
                return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            }
            return "\(item.previewText.count) 个字符"
        case .link:
            let raw = item.plainText ?? item.previewText
            if let url = URL(string: raw) {
                let path = url.path
                if !path.isEmpty && path != "/" {
                    return "\(url.scheme?.uppercased() ?? "URL") · \(raw.count) 字符"
                }
            }
            return "\(raw.count) 个字符"
        case .image:
            let dims = item.previewText.hasPrefix("图片 ")
                ? String(item.previewText.dropFirst(3))
                : item.previewText
            if let bytes = item.payloadByteSize {
                let sizeStr = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                return "\(dims) · \(sizeStr)"
            }
            return dims
        case .color:
            let hex = item.previewText.trimmingCharacters(in: .whitespacesAndNewlines)
            return "RGB " + Self.rgbText(of: hex)
        case .fileURL:
            let paths = (item.plainText ?? "").split(separator: "\n").map(String.init)
            if paths.count > 1 { return "共 \(paths.count) 个项目" }
            if let first = paths.first {
                let ext = URL(fileURLWithPath: first).pathExtension.uppercased()
                if !ext.isEmpty { return "\(ext) 文件" }
            }
            return "本地项目"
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
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(increaseContrast ? 0.24 : 0.10), lineWidth: 0.5)
                    )
                    .frame(maxWidth: min(side * 0.82, image.size.width), maxHeight: min(side * 0.62, image.size.height))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 32))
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

    /// Heuristic to render multi-line code snippets in SF Mono for cleaner scanning.
    private static func looksLikeCode(_ text: String) -> Bool {
        guard text.contains("\n") else { return false }
        let markers = ["func ", "let ", "var ", "const ", "import ", "class ", "struct ", "def ", "return ", " => ", " -> ", "();", "{\n"]
        var hits = 0
        for marker in markers where text.contains(marker) {
            hits += 1
            if hits >= 2 { return true }
        }
        return false
    }

    /// Text is cut to the lines that can show. Without the limit a long clip
    /// would be laid out in full, line after line, only to be clipped, which
    /// is most of the cost of bringing a row of cards on screen.
    private var textPreview: some View {
        let isCode = Self.looksLikeCode(item.previewText)
        let size = isCode ? max(11, previewFontSize - 1) : previewFontSize
        let lines = max(1, Int((side - Self.headerHeight - 34) / (size * 1.32)))
        return Text(item.previewText)
            .font(.system(size: size, design: isCode ? .monospaced : .default))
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
                .lineLimit(5)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filePreview: some View {
        let paths = (item.plainText ?? "").split(separator: "\n").map(String.init)
        let folder = (paths.first ?? item.previewText) as NSString
        let parentPath = (folder.deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
        return VStack(spacing: 8) {
            if let icon = fileIcon.image {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 52, height: 52)
            } else {
                Image(systemName: paths.count > 1 ? "doc.on.doc" : "doc")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 3) {
                Text(item.previewText)
                    .font(.system(size: previewFontSize, weight: .semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                Text(paths.count > 1 ? "及其他 \(paths.count - 1) 个项目" : parentPath)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var colorPreview: some View {
        let hex = item.previewText.trimmingCharacters(in: .whitespacesAndNewlines)
        let rgba = HexRGBA(hex: hex)
        return VStack(alignment: .leading, spacing: 8) {
            ZStack {
                if (rgba?.a ?? 255) < 255 {
                    CheckerboardView(tileSize: 7)
                }
                Color(hex: hex) ?? .gray
            }
            .frame(minHeight: 48, maxHeight: 88)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(increaseContrast ? 0.28 : 0.14),
                        lineWidth: increaseContrast ? 1.0 : 0.5
                    )
            )
            Text(hex)
                .font(.system(size: previewFontSize, design: .monospaced).weight(.medium))
                .foregroundStyle(.primary)
        }
    }

    static func rgbText(of hex: String) -> String {
        HexRGBA(hex: hex)?.rgbLabel ?? "—"
    }
}

package struct HexRGBA: Equatable {
    package let r: Int
    package let g: Int
    package let b: Int
    package let a: Int

    package var rgbLabel: String {
        if a < 255 {
            let alphaPercent = Int((Double(a) / 255.0 * 100.0).rounded())
            return "\(r), \(g), \(b) · \(alphaPercent)%"
        }
        return "\(r), \(g), \(b)"
    }

    package init?(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("#") else { return nil }
        value.removeFirst()
        guard [3, 6, 8].contains(value.count),
              let number = UInt64(value, radix: 16) else { return nil }
        switch value.count {
        case 3:
            r = Int((number >> 8) & 0xF) * 17
            g = Int((number >> 4) & 0xF) * 17
            b = Int(number & 0xF) * 17
            a = 255
        case 6:
            r = Int((number >> 16) & 0xFF)
            g = Int((number >> 8) & 0xFF)
            b = Int(number & 0xFF)
            a = 255
        default:
            r = Int((number >> 24) & 0xFF)
            g = Int((number >> 16) & 0xFF)
            b = Int((number >> 8) & 0xFF)
            a = Int(number & 0xFF)
        }
    }
}

private extension Color {
    init?(hex: String) {
        guard let rgba = HexRGBA(hex: hex) else { return nil }
        self.init(
            .sRGB,
            red: Double(rgba.r) / 255,
            green: Double(rgba.g) / 255,
            blue: Double(rgba.b) / 255,
            opacity: Double(rgba.a) / 255
        )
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
