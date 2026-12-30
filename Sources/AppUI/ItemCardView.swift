import AppStorage
import QuartzCore
import SwiftUI

/// A history card with a fixed source header and footer around a flexible preview.
struct ItemCardView: View {
    let item: ClipItemDTO
    /// Read only by the ring and the multi-select mark below: moving the
    /// selection redraws those, never this card's whole body.
    let selection: SelectionModel
    let isPinned: Bool
    @ObservedObject var thumbnail: MediaSlot
    @ObservedObject var fileIcon: MediaSlot
    @ObservedObject var sourceIcon: MediaSlot
    @ObservedObject var favicon: MediaSlot
    let size: CGSize
    let previewFontSize: CGFloat
    var shortcutIndex: Int? = nil
    var theme: PanelThemeStyle = .paste
    var showFavicon: Bool = true
    var increaseContrast: Bool = false
    var reduceTransparency: Bool = false

    static let cornerRadius: CGFloat = 15
    static let headerHeight: CGFloat = 52
    static let padding: CGFloat = 13

    private var cardRadius: CGFloat { theme.cardCornerRadius }
    private var isCompact: Bool { size.height < 140 }
    private var resolvedHeaderHeight: CGFloat { isCompact ? 30 : theme.headerHeight }

    var body: some View {
        let shadow = theme.cardShadowStyle
        ZStack(alignment: .topTrailing) {
            CardBackdrop(theme: theme, reduceTransparency: reduceTransparency)

            VStack(alignment: .leading, spacing: 0) {
                if isCompact { compactHeader } else { header }

                VStack(alignment: .leading, spacing: 0) {
                    preview
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .clipped()
                        .padding(.bottom, isCompact ? 7 : 4)
                    if !isCompact { footer }
                }
                .padding(.horizontal, Self.padding)
                .padding(.top, bodyTopPadding)
            }

            if !isCompact && showsFloatingIcon {
                floatingIconOverlay
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .strokeBorder(
                    theme.cardBorderColor(increaseContrast: increaseContrast),
                    lineWidth: increaseContrast ? 1.0 : 0.5
                )
        )
        .shadow(color: shadow.color, radius: shadow.radius, x: 0, y: shadow.y)
        .contentShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("双击或按回车粘贴，按空格预览")
        .accessibilityAddTraits(.isButton)
    }

    private var bodyTopPadding: CGFloat {
        if isCompact { return 6 }
        switch theme.headerStyle {
        case .pasteFloating, .midnightGradient:
            // Clears the floating icon's 5-6 pt overhang below the header seam cleanly.
            return 13
        case .frostedTint, .editorialBand:
            return 10
        case .minimalAccentBar:
            return 9
        }
    }

    private var showsFloatingIcon: Bool {
        switch theme.headerStyle {
        case .pasteFloating, .midnightGradient:
            return sourceIcon.image != nil
        case .frostedTint, .minimalAccentBar, .editorialBand:
            return false
        }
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

    // MARK: - Header

    private var headerBaseNSColor: NSColor {
        let hue = CardSourcePalette.resolvedHue(
            sourceHue: sourceIcon.sourceHue,
            bundleID: item.sourceBundleID,
            contentType: item.type
        )
        return theme.headerNSColor(forHue: hue, increaseContrast: increaseContrast)
    }

    private var headerBaseColor: Color {
        Color(nsColor: headerBaseNSColor)
    }

    /// Keep the source and quick-paste shortcut visible even with the queue
    /// open at 25% height. The remaining space belongs to the preview.
    private var compactHeader: some View {
        HStack(spacing: 4) {
            if let icon = sourceIcon.image {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            }
            Text(item.type.displayName).lineLimit(1)
            if isPinned { Image(systemName: "pin.fill") }
            MultiSelectMark(selection: selection, id: item.id)
            Spacer(minLength: 0)
            if let shortcutIndex { Text("⌘\(shortcutIndex)").monospacedDigit() }
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color(nsColor: PanelThemeStyle.headerInk(on: headerBaseNSColor).primary))
        .padding(.horizontal, 9)
        .frame(height: resolvedHeaderHeight)
        .background(headerBaseColor)
    }

    @ViewBuilder
    private var header: some View {
        switch theme.headerStyle {
        case .pasteFloating:
            pasteHeader
        case .frostedTint:
            liquidGlassHeader
        case .minimalAccentBar:
            minimalHeader
        case .editorialBand:
            editorialHeader
        case .midnightGradient:
            midnightHeader
        }
    }

    /// Signature Paste-style vibrant colored band with subtle vertical sheen and adaptive ink.
    private var pasteHeader: some View {
        let base = headerBaseNSColor
        let ink = PanelThemeStyle.headerInk(on: base)
        let topColor = Color(nsColor: base.lightened(by: 0.06))
        let bottomColor = Color(nsColor: base.darkened(by: 0.04))
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(item.type.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: ink.primary))
                        .lineLimit(1)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(nsColor: ink.primary))
                            .help("已收藏")
                            .accessibilityHidden(true)
                    }
                    MultiSelectMark(selection: selection, id: item.id)
                        .foregroundStyle(Color(nsColor: ink.primary))
                }
                Text(Self.relativeDate(item.lastUsedAt))
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Color(nsColor: ink.secondary))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if sourceIcon.image != nil {
                // Space reserved for the floating icon overlay straddling the seam.
                Color.clear.frame(width: 44, height: 1)
            } else if let appName = item.sourceAppName, !appName.isEmpty {
                appNamePill(appName, darkInk: ink.isDarkInk)
            }
        }
        .frame(height: resolvedHeaderHeight)
        .padding(.leading, Self.padding)
        .padding(.trailing, 10)
        .background(
            LinearGradient(colors: [topColor, bottomColor], startPoint: .top, endPoint: .bottom)
        )
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.black.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    /// Floating macOS app icon straddling the bottom edge of the header into the top-right padding zone.
    @ViewBuilder
    private var floatingIconOverlay: some View {
        if let icon = sourceIcon.image {
            let iconSize: CGFloat = theme == .paste ? 40 : 38
            let topOffset: CGFloat = resolvedHeaderHeight - iconSize + (theme == .paste ? 6 : 5)
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: iconSize, height: iconSize)
                .shadow(color: .black.opacity(theme == .midnight ? 0.36 : 0.22), radius: 4, x: 0, y: 2)
                .padding(.top, topOffset)
                .padding(.trailing, 10)
                .help(item.sourceAppName ?? "")
                .accessibilityHidden(true)
        }
    }

    /// Airy translucent tinted header for Liquid Glass theme.
    private var liquidGlassHeader: some View {
        let tintFill = Color(nsColor: .clipDynamic(
            light: headerBaseNSColor.withAlphaComponent(increaseContrast ? 0.22 : 0.13),
            dark: headerBaseNSColor.withAlphaComponent(increaseContrast ? 0.36 : 0.24)
        ))
        let tintFade = Color(nsColor: .clipDynamic(
            light: headerBaseNSColor.withAlphaComponent(increaseContrast ? 0.11 : 0.05),
            dark: headerBaseNSColor.withAlphaComponent(increaseContrast ? 0.20 : 0.11)
        ))
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(headerBaseColor)
                        .frame(width: 7, height: 7)
                    Text(item.type.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.primaryTextColor)
                        .lineLimit(1)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(headerBaseColor)
                            .help("已收藏")
                            .accessibilityHidden(true)
                    }
                    MultiSelectMark(selection: selection, id: item.id)
                        .foregroundStyle(theme.selectionAccentColor)
                }
                Text(Self.relativeDate(item.lastUsedAt))
                    .font(.system(size: 11))
                    .foregroundStyle(theme.secondaryTextColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            inlineSourceBadge(iconSize: 30, onSolidHeader: false)
        }
        .frame(height: resolvedHeaderHeight)
        .padding(.horizontal, Self.padding)
        .background(
            LinearGradient(colors: [tintFill, tintFade], startPoint: .top, endPoint: .bottom)
        )
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.dividerColor)
                .frame(height: 0.5)
        }
    }

    /// Clean Swiss minimalist header: slim 3.5 pt top accent stripe + unified canvas header.
    private var minimalHeader: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(headerBaseColor)
                .frame(height: 3.5)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(item.type.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.primaryTextColor)
                            .lineLimit(1)
                        if isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(headerBaseColor)
                                .help("已收藏")
                                .accessibilityHidden(true)
                        }
                        MultiSelectMark(selection: selection, id: item.id)
                            .foregroundStyle(theme.selectionAccentColor)
                    }
                    Text(Self.relativeDate(item.lastUsedAt))
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.secondaryTextColor)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                inlineSourceBadge(iconSize: 26, onSolidHeader: false)
            }
            .frame(height: resolvedHeaderHeight - 3.5)
            .padding(.horizontal, Self.padding)

            Rectangle()
                .fill(theme.dividerColor)
                .frame(height: 0.5)
                .padding(.horizontal, Self.padding)
        }
    }

    /// Warm stationery header band for the Paper theme.
    private var editorialHeader: some View {
        let base = headerBaseNSColor
        let ink = PanelThemeStyle.headerInk(on: base)
        let topColor = Color(nsColor: base.lightened(by: 0.04))
        let bottomColor = Color(nsColor: base.darkened(by: 0.04))
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(item.type.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: ink.primary))
                        .lineLimit(1)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(nsColor: ink.primary))
                            .help("已收藏")
                            .accessibilityHidden(true)
                    }
                    MultiSelectMark(selection: selection, id: item.id)
                        .foregroundStyle(Color(nsColor: ink.primary))
                }
                Text(Self.relativeDate(item.lastUsedAt))
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: ink.secondary))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            inlineSourceBadge(iconSize: 32, onSolidHeader: true, darkInk: ink.isDarkInk)
        }
        .frame(height: resolvedHeaderHeight)
        .padding(.leading, Self.padding)
        .padding(.trailing, 10)
        .background(
            LinearGradient(colors: [topColor, bottomColor], startPoint: .top, endPoint: .bottom)
        )
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.black.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    /// Rich jewel gradient header with a subtle luminous edge line for the Midnight theme.
    private var midnightHeader: some View {
        let base = headerBaseNSColor
        let ink = PanelThemeStyle.headerInk(on: base)
        let topColor = Color(nsColor: base.lightened(by: 0.05))
        let bottomColor = Color(nsColor: base.darkened(by: 0.16))
        let rimColor = Color(nsColor: base.lightened(by: 0.34)).opacity(0.70)
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(item.type.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: ink.primary))
                        .lineLimit(1)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(nsColor: ink.primary))
                            .help("已收藏")
                            .accessibilityHidden(true)
                    }
                    MultiSelectMark(selection: selection, id: item.id)
                        .foregroundStyle(Color(nsColor: ink.primary))
                }
                Text(Self.relativeDate(item.lastUsedAt))
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: ink.secondary))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if sourceIcon.image != nil {
                Color.clear.frame(width: 42, height: 1)
            } else if let appName = item.sourceAppName, !appName.isEmpty {
                appNamePill(appName, darkInk: ink.isDarkInk)
            }
        }
        .frame(height: resolvedHeaderHeight)
        .padding(.leading, Self.padding)
        .padding(.trailing, 10)
        .background(
            LinearGradient(colors: [topColor, bottomColor], startPoint: .top, endPoint: .bottom)
        )
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(rimColor)
                .frame(height: 1)
        }
    }

    @ViewBuilder
    private func inlineSourceBadge(iconSize: CGFloat, onSolidHeader: Bool, darkInk: Bool = false) -> some View {
        if let icon = sourceIcon.image {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: iconSize, height: iconSize)
                .shadow(color: .black.opacity(onSolidHeader ? 0.18 : 0.10), radius: 2, y: 1)
                .help(item.sourceAppName ?? "")
                .accessibilityHidden(true)
        } else if let appName = item.sourceAppName, !appName.isEmpty {
            if onSolidHeader {
                appNamePill(appName, darkInk: darkInk)
            } else {
                Text(appName)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(theme.secondaryTextColor)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(theme.shortcutBadgeFill(increaseContrast: increaseContrast), in: Capsule())
            }
        }
    }

    private func appNamePill(_ appName: String, darkInk: Bool) -> some View {
        Text(appName)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(darkInk ? Color.black.opacity(0.82) : Color.white.opacity(0.92))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                (darkInk ? Color.black.opacity(0.11) : Color.black.opacity(0.22)),
                in: Capsule()
            )
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 6) {
            Text(footerDetail)
                .font(.system(size: 11, design: theme == .midnight ? .monospaced : .default))
                .monospacedDigit()
                .foregroundStyle(theme.secondaryTextColor)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let shortcutIndex, (1...9).contains(shortcutIndex) {
                Text("⌘\(shortcutIndex)")
                    .font(.system(size: 10.5, weight: .medium, design: theme == .midnight ? .monospaced : .rounded))
                    .monospacedDigit()
                    .foregroundStyle(theme.secondaryTextColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        theme.shortcutBadgeFill(increaseContrast: increaseContrast),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            theme.cardBorderColor(increaseContrast: increaseContrast),
                            lineWidth: 0.5
                        )
                    )
            }
        }
        .padding(.bottom, 8)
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
            return FaviconService.displayHost(for: raw)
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

    /// Bucket Retina thumbnail sizes so small changes don't restart decoding.
    static func thumbnailPixels(for size: CGSize) -> Int {
        let longestEdge = max(size.width - 2 * padding, size.height - 72)
        return max(MediaSlot.prefetchPixels, Int(ceil(longestEdge / 64)) * 128)
    }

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
                            .strokeBorder(theme.cardBorderColor(increaseContrast: increaseContrast), lineWidth: 0.5)
                    )
                    .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 32))
                    .foregroundStyle(theme.secondaryTextColor)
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
    @ViewBuilder
    private var textPreview: some View {
        let isCode = Self.looksLikeCode(item.previewText)
        let fontSize = isCode ? max(11, previewFontSize - 1.5) : previewFontSize
        let availableHeight = size.height - resolvedHeaderHeight - bodyTopPadding - (isCompact ? 7 : 32)
        let lines = max(1, Int(availableHeight / (fontSize * 1.42)))
        // The stored preview ends at 500 characters. Use a bounded prefix of
        // the resident text for larger cards, without reading payloads from disk.
        let text = lines > 10
            ? String((item.plainText ?? item.previewText).prefix(1800))
            : item.previewText
        if isCode {
            Text(text)
                .font(.system(size: fontSize, design: .monospaced))
                .lineSpacing(2)
                .lineLimit(max(1, lines - 1))
                .multilineTextAlignment(.leading)
                .foregroundStyle(theme.primaryTextColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, isCompact ? 2 : 7)
                .background(
                    theme.codeBlockFill,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
        } else {
            Text(text)
                .font(.system(size: fontSize))
                .lineSpacing(2.5)
                .lineLimit(lines)
                .multilineTextAlignment(.leading)
                .foregroundStyle(theme.primaryTextColor)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Paste-style centered link preview: prominent hero website icon + clean title + scannable path.
    private var linkPreview: some View {
        let raw = item.plainText ?? item.previewText
        let title = FaviconService.displayTitle(for: raw)
        let host = FaviconService.displayHost(for: raw)
        let path = FaviconService.displayPath(for: raw)
        let subtitle: String? = {
            if let path { return path }
            if title.lowercased() != host.lowercased() { return host }
            return nil
        }()
        let compact = size.height < 195
        return VStack(spacing: compact ? 7 : 10) {
            if size.height >= 160 { linkHeroIcon }

            VStack(spacing: 3) {
                Text(title)
                    .font(.system(size: min(15, max(12.5, previewFontSize)), weight: .semibold))
                    .foregroundStyle(theme.primaryTextColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(subtitle == nil ? 2 : 1)
                    .truncationMode(.middle)
                if let subtitle, size.height >= 190 {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .lineSpacing(1.5)
                        .foregroundStyle(theme.secondaryTextColor)
                        .multilineTextAlignment(.center)
                        .lineLimit(size.height >= 280 ? 4 : 2)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var iconSide: CGFloat {
        min(88, max(32, (size.height * 0.225).rounded()))
    }

    /// Adaptive Paste-style hero icon squircle:
    /// - Full-bleed opaque icons render edge-to-edge like native macOS app icons.
    /// - Transparent colorful logos sit on a sleek frosted tile (never a harsh white sticker on dark cards).
    /// - Transparent dark monochrome logos automatically receive a crisp light pearl tile in dark mode.
    @ViewBuilder
    private var linkHeroIcon: some View {
        let tileSide = iconSide
        let shape = RoundedRectangle(cornerRadius: tileSide / 4, style: .continuous)

        if showFavicon, let icon = favicon.image {
            let style = favicon.faviconStyle
            if style.isFullBleedOpaque && !style.isSmallSource {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: tileSide, height: tileSide)
                    .clipShape(shape)
                    .overlay(
                        shape.strokeBorder(
                            theme.cardBorderColor(increaseContrast: increaseContrast),
                            lineWidth: 0.5
                        )
                    )
                    .shadow(color: .black.opacity(0.18), radius: 6, x: 0, y: 2.5)
                    .accessibilityHidden(true)
            } else {
                let innerSide = style.isSmallSource ? min(28, tileSide / 2) : tileSide * 0.66
                let tileFill: Color = style.needsLightBacking
                    ? Color(nsColor: .clipDynamic(
                        light: NSColor.black.withAlphaComponent(0.045),
                        dark: NSColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 0.94)
                    ))
                    : Color(nsColor: .clipDynamic(
                        light: NSColor.black.withAlphaComponent(0.045),
                        dark: NSColor.white.withAlphaComponent(0.085)
                    ))
                let tileStroke: Color = style.needsLightBacking
                    ? Color(nsColor: .clipDynamic(
                        light: NSColor.black.withAlphaComponent(0.08),
                        dark: NSColor.white.withAlphaComponent(0.28)
                    ))
                    : Color(nsColor: .clipDynamic(
                        light: NSColor.black.withAlphaComponent(0.07),
                        dark: NSColor.white.withAlphaComponent(0.13)
                    ))

                ZStack {
                    shape.fill(tileFill)
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: innerSide, height: innerSide)
                }
                .frame(width: tileSide, height: tileSide)
                .overlay(shape.strokeBorder(tileStroke, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.14), radius: 5, x: 0, y: 2)
                .accessibilityHidden(true)
            }
        } else {
            ZStack {
                shape.fill(headerBaseColor.opacity(0.14))
                Image(systemName: "globe")
                    .font(.system(size: tileSide * 0.42, weight: .medium))
                    .foregroundStyle(headerBaseColor)
            }
            .frame(width: tileSide, height: tileSide)
            .overlay(
                shape.strokeBorder(headerBaseColor.opacity(0.24), lineWidth: 0.5)
            )
            .accessibilityHidden(true)
        }
    }

    private var filePreview: some View {
        let paths = (item.plainText ?? "").split(separator: "\n").map(String.init)
        let folder = (paths.first ?? item.previewText) as NSString
        let parentPath = (folder.deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
        return VStack(spacing: 8) {
            if size.height >= 170 {
                if let icon = fileIcon.image {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: iconSide, height: iconSide)
                } else {
                    Image(systemName: paths.count > 1 ? "doc.on.doc" : "doc")
                        .font(.system(size: iconSide * 0.68))
                        .foregroundStyle(theme.secondaryTextColor)
                }
            }
            VStack(spacing: 3) {
                Text(item.previewText)
                    .font(.system(size: previewFontSize, weight: .semibold))
                    .foregroundStyle(theme.primaryTextColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(size.height >= 280 ? 4 : 2)
                if size.height >= 190 {
                    Text(paths.count > 1 ? "及其他 \(paths.count - 1) 个项目" : parentPath)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.secondaryTextColor)
                        .lineLimit(size.height >= 280 ? 2 : 1)
                        .truncationMode(.head)
                }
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        theme.cardBorderColor(increaseContrast: increaseContrast),
                        lineWidth: increaseContrast ? 1.0 : 0.5
                    )
            )
            Text(hex)
                .font(.system(size: previewFontSize, design: .monospaced).weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .foregroundStyle(theme.primaryTextColor)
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
    var theme: PanelThemeStyle
    var reduceTransparency: Bool

    func makeNSView(context: Context) -> CardBackdropView {
        let view = CardBackdropView()
        view.configure(theme: theme, reduceTransparency: reduceTransparency)
        return view
    }

    func updateNSView(_ view: CardBackdropView, context: Context) {
        view.configure(theme: theme, reduceTransparency: reduceTransparency)
    }

    final class CardBackdropView: NSView {
        private var theme: PanelThemeStyle = .paste
        private var reduceTransparency = false
        private var isHovering = false { didSet { if oldValue != isHovering { update() } } }
        private var tracking: NSTrackingArea?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            update()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(theme: PanelThemeStyle, reduceTransparency: Bool) {
            guard self.theme != theme || self.reduceTransparency != reduceTransparency else { return }
            self.theme = theme
            self.reduceTransparency = reduceTransparency
            update()
        }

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
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                let color = isHovering
                    ? theme.cardHoverFillNSColor(dark: dark, reduceTransparency: reduceTransparency)
                    : theme.cardFillNSColor(dark: dark, reduceTransparency: reduceTransparency)
                layer?.backgroundColor = color.cgColor
            }
            CATransaction.commit()
        }
    }
}
