import AppKit
import AppStorage
import Foundation

/// Visual properties analyzed once per favicon so cards render full-bleed icons edge-to-edge,
/// colorful transparent logos on frosted tiles, and dark monochrome logos on crisp light backings.
public struct FaviconVisualStyle: Equatable, Sendable {
    public let isFullBleedOpaque: Bool
    public let needsLightBacking: Bool
    public let isSmallSource: Bool

    public static let standard = FaviconVisualStyle(
        isFullBleedOpaque: false,
        needsLightBacking: false,
        isSmallSource: false
    )
}

/// Resolves and caches website favicons strictly by public hostname (never sending URL paths,
/// query strings, fragments, cookies, or local/private network addresses).
public final class FaviconService: Sendable {
    private let cacheDirectory: URL
    private let session: URLSession
    private let state = FaviconState()

    /// Retry cooldown for hosts that failed resolution (e.g. expired tunnel URLs).
    private static let failureCooldown: TimeInterval = 6 * 60 * 60
    /// Hard ceiling on downloaded HTML or image bytes per request.
    private static let maxHTMLBytes = 128 * 1024
    private static let maxImageBytes = 768 * 1024

    /// Multi-tenant hosting/tunnel suffixes where we should never fall back to the parent domain
    /// or send ephemeral subdomain names to third-party favicon services.
    private static let isolatedSubdomainSuffixes: Set<String> = [
        "trycloudflare.com",
        "ngrok.io",
        "ngrok-free.app",
        "ngrok.app",
        "localtunnel.me",
        "serveo.net",
        "github.io",
        "gitlab.io",
        "pages.dev",
        "workers.dev",
        "vercel.app",
        "netlify.app",
        "herokuapp.com",
        "onrender.com",
        "fly.dev",
        "appspot.com",
        "web.app",
        "firebaseapp.com",
        "amazonaws.com",
        "azurewebsites.net",
        "replit.dev",
        "repl.co",
    ]

    /// Known multi-part public suffixes so parent-domain fallback stops at the registrable domain.
    private static let twoPartTLDs: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk",
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp",
        "com.au", "net.au", "org.au", "edu.au",
        "com.hk", "com.tw", "com.sg", "com.br", "co.kr",
    ]

    /// Clean human-friendly names for common developer & daily domains (works even offline or behind login walls).
    private static let knownSiteNames: [String: String] = [
        "colab.research.google.com": "Google Colab",
        "dash.cloudflare.com": "Cloudflare",
        "developers.cloudflare.com": "Cloudflare Docs",
        "cloudflare.com": "Cloudflare",
        "github.com": "GitHub",
        "gist.github.com": "GitHub Gist",
        "gitlab.com": "GitLab",
        "developer.apple.com": "Apple Developer",
        "apple.com": "Apple",
        "docs.google.com": "Google Docs",
        "drive.google.com": "Google Drive",
        "mail.google.com": "Gmail",
        "gemini.google.com": "Gemini",
        "ai.google.dev": "Google AI",
        "aistudio.google.com": "Google AI Studio",
        "console.cloud.google.com": "Google Cloud",
        "chatgpt.com": "ChatGPT",
        "chat.openai.com": "ChatGPT",
        "platform.openai.com": "OpenAI Platform",
        "openai.com": "OpenAI",
        "claude.ai": "Claude",
        "console.anthropic.com": "Anthropic Console",
        "huggingface.co": "Hugging Face",
        "kaggle.com": "Kaggle",
        "figma.com": "Figma",
        "notion.so": "Notion",
        "linear.app": "Linear",
        "vercel.com": "Vercel",
        "supabase.com": "Supabase",
        "stackoverflow.com": "Stack Overflow",
        "npmjs.com": "npm",
        "pypi.org": "PyPI",
        "youtube.com": "YouTube",
        "youtu.be": "YouTube",
        "x.com": "X",
        "twitter.com": "X",
        "reddit.com": "Reddit",
        "bilibili.com": "哔哩哔哩",
        "zhihu.com": "知乎",
        "juejin.cn": "掘金",
        "feishu.cn": "飞书",
        "yuque.com": "语雀",
        "v2ex.com": "V2EX",
        "xiaohongshu.com": "小红书",
        "weibo.com": "微博",
        "taobao.com": "淘宝",
        "jd.com": "京东",
    ]

    public init(cacheDirectory: URL? = nil) {
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.cacheDirectory = appSupport
                .appendingPathComponent("ClipDeck", isDirectory: true)
                .appendingPathComponent("favicons-v2", isDirectory: true)
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 7.0
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            "Accept": "image/png,image/webp,image/x-icon,image/*;q=0.9,*/*;q=0.5",
        ]
        self.session = URLSession(configuration: config)
    }

    // MARK: - Public host validation & readable presentation

    /// Extracts a normalized public hostname eligible for favicon resolution, or `nil` for
    /// non-HTTP(S) schemes, localhost, `.local`, private/LAN ranges, or raw IP addresses.
    public static func publicHost(from rawURL: String) -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              var host = url.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host.contains("."), !host.contains(":") else { return nil }
        if isPrivateOrLocalHost(host) || isIPv4Literal(host) { return nil }
        return host
    }

    /// Clean human-readable site title for a link card (curated brand name, or cleaned host).
    public static func displayTitle(for rawURL: String) -> String {
        guard let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              var host = url.host?.lowercased(), !host.isEmpty else {
            return rawURL
        }
        while host.hasSuffix(".") { host.removeLast() }
        if let exact = knownSiteNames[host] { return exact }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if let exactBare = knownSiteNames[bare] { return exactBare }
        return bare
    }

    /// Clean domain label for the link card footer (strips `www.`).
    public static func displayHost(for rawURL: String) -> String {
        guard let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              var host = url.host?.lowercased(), !host.isEmpty else {
            return "URL"
        }
        while host.hasSuffix(".") { host.removeLast() }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Clean path + query + fragment summary (without repeating `https://host`) so users can
    /// distinguish multiple links from the same site without staring at raw protocol boilerplate.
    public static func displayPath(for rawURL: String) -> String? {
        guard let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        var result = url.path
        if result == "/" { result = "" }
        if let query = url.query, !query.isEmpty {
            result += "?\(query)"
        }
        if let fragment = url.fragment, !fragment.isEmpty {
            result += "#\(fragment)"
        }
        let cleaned = result.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { return nil }
        return cleaned.hasPrefix("/") ? String(cleaned.dropFirst()) : cleaned
    }

    static func isPrivateOrLocalHost(_ host: String) -> Bool {
        if host == "localhost" { return true }
        let blockedSuffixes = [".localhost", ".local", ".internal", ".lan", ".home", ".corp", ".intranet", ".localdomain"]
        if blockedSuffixes.contains(where: { host.hasSuffix($0) }) { return true }
        return false
    }

    static func isIPv4Literal(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { UInt8($0) != nil }
    }

    package static func isIsolatedSubdomain(_ host: String) -> Bool {
        for suffix in isolatedSubdomainSuffixes {
            if host == suffix || host.hasSuffix("." + suffix) {
                return true
            }
        }
        return false
    }

    /// Returns the parent registrable domain for a subdomain (e.g. `dash.cloudflare.com` -> `cloudflare.com`),
    /// or `nil` if already an apex domain or under an isolated multi-tenant suffix.
    package static func parentDomain(of host: String) -> String? {
        guard !isIsolatedSubdomain(host) else { return nil }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 3 else { return nil }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        if twoPartTLDs.contains(lastTwo) {
            guard labels.count >= 4 else { return nil }
            return labels.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }

    // MARK: - Visual style analysis

    /// Inspects corners and opaque pixel luminance so cards know whether to render an icon
    /// full-bleed (app-icon style), on a frosted dark/light tile, or on a crisp light backing.
    public static func analyzeVisualStyle(of image: NSImage) -> FaviconVisualStyle {
        let side = 24
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: side,
                  pixelsHigh: side,
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bytesPerRow: 0,
                  bitsPerPixel: 0
              ),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return .standard
        }
        ctx.cgContext.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        let nativeMax = max(cgImage.width, cgImage.height)
        let isSmall = nativeMax > 0 && nativeMax <= 28

        // Check corner opacity to detect square/full-bleed icons (like Apple Touch Icons).
        let cornerCoords = [(1, 1), (side - 2, 1), (1, side - 2), (side - 2, side - 2)]
        var opaqueCorners = 0
        for (x, y) in cornerCoords {
            if let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.85 {
                opaqueCorners += 1
            }
        }
        let isFullBleedOpaque = opaqueCorners >= 3

        // Measure weighted luminance of opaque pixels to detect dark logos that vanish on dark cards.
        var totalWeight: CGFloat = 0
        var lumSum: CGFloat = 0
        for y in 0..<side {
            for x in 0..<side {
                guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.35 else { continue }
                let w = c.alphaComponent
                totalWeight += w
                lumSum += c.wcagLuminance * w
            }
        }
        let avgLum = totalWeight > 0 ? lumSum / totalWeight : 0.5
        // Very dark transparent logos (GitHub #24292F, Apple, Vercel, X, ChatGPT) need a crisp light tile in dark mode.
        let needsLightBacking = !isFullBleedOpaque && avgLum < 0.14

        return FaviconVisualStyle(
            isFullBleedOpaque: isFullBleedOpaque,
            needsLightBacking: needsLightBacking,
            isSmallSource: isSmall
        )
    }

    // MARK: - Disk cache helpers

    private func cacheFileURL(for host: String) -> URL {
        let digest = PayloadStore.sha256Hex(of: Data(host.utf8))
        return cacheDirectory.appendingPathComponent("\(digest).png")
    }

    public func cachedImage(forHost host: String) -> NSImage? {
        let fileURL = cacheFileURL(for: host)
        guard let data = try? Data(contentsOf: fileURL),
              let image = NSImage(data: data),
              image.size.width > 0, image.size.height > 0 else {
            return nil
        }
        return image
    }

    public func clearCache() {
        state.clearFailures()
        try? FileManager.default.removeItem(at: cacheDirectory)
    }

    // MARK: - Resolution pipeline

    /// Resolves a crisp high-res favicon image for `host`, checking disk cache first, then direct origin
    /// HTML/icon endpoints, and finally public favicon caches for non-isolated public domains.
    public func fetchFavicon(forHost host: String) async -> NSImage? {
        if let cached = cachedImage(forHost: host) {
            return cached
        }
        if state.isInCooldown(host: host, cooldown: Self.failureCooldown) {
            return nil
        }

        if let pngData = await resolveIconPNGData(forHost: host),
           let image = NSImage(data: pngData) {
            saveToDisk(pngData, host: host)
            return image
        }

        state.recordFailure(host: host)
        return nil
    }

    private func saveToDisk(_ pngData: Data, host: String) {
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try pngData.write(to: cacheFileURL(for: host), options: .atomic)
        } catch {
            // Disk cache is best-effort; in-memory MediaSlot still holds the image.
        }
    }

    private func resolveIconPNGData(forHost host: String) async -> Data? {
        // 1. Direct fetch on the exact host: HTML <link rel="icon"> + standard icon paths.
        if let direct = await fetchDirectly(host: host) {
            return direct
        }

        // Ephemeral tunnels / multi-tenant subdomains stop after direct fetch (no leakage or fake icons).
        if Self.isIsolatedSubdomain(host) {
            return nil
        }

        // 2. Public favicon service fallback (strictly host-only) for sites behind bot protection / login walls.
        if let fallback = await fetchFromPublicServices(host: host) {
            return fallback
        }

        // 3. Parent registrable domain fallback (e.g. dash.cloudflare.com -> cloudflare.com).
        if let parent = Self.parentDomain(of: host) {
            if let parentCached = try? Data(contentsOf: cacheFileURL(for: parent)),
               NSImage(data: parentCached) != nil {
                return parentCached
            }
            if let directParent = await fetchDirectly(host: parent) {
                saveToDisk(directParent, host: parent)
                return directParent
            }
            if let serviceParent = await fetchFromPublicServices(host: parent) {
                saveToDisk(serviceParent, host: parent)
                return serviceParent
            }
        }

        return nil
    }

    private func fetchDirectly(host: String) async -> Data? {
        guard let origin = URL(string: "https://\(host)/") else { return nil }

        // Parse <link rel="icon" / "apple-touch-icon"> from the landing page head first for high-res icons.
        // Skip HTML icon tags if the site redirected to an unrelated auth/login host (e.g. accounts.google.com).
        if let (htmlData, finalURL) = await fetchData(from: origin, maxBytes: Self.maxHTMLBytes, acceptHTML: true),
           Self.isSameSiteDestination(requestedHost: host, finalURL: finalURL),
           let html = String(data: htmlData, encoding: .utf8) ?? String(data: htmlData, encoding: .isoLatin1) {
            let candidates = Self.extractIconURLs(fromHTML: html, baseURL: finalURL ?? origin)
            for candidate in candidates.prefix(4) {
                if let png = await fetchAndNormalizeImage(from: candidate, minPixelSize: 16) {
                    return png
                }
            }
        }

        // Standard direct endpoints on the origin (prefer high-res apple-touch-icon first).
        for path in ["apple-touch-icon.png", "apple-touch-icon-precomposed.png", "favicon.ico"] {
            if let url = URL(string: "https://\(host)/\(path)"),
               let png = await fetchAndNormalizeImage(from: url, minPixelSize: 16) {
                return png
            }
        }
        return nil
    }

    package static func isSameSiteDestination(requestedHost: String, finalURL: URL?) -> Bool {
        guard let finalHost = finalURL?.host?.lowercased() else { return true }
        if finalHost == requestedHost || finalHost == "www.\(requestedHost)" || "www.\(finalHost)" == requestedHost {
            return true
        }
        let authPrefixes = ["accounts.", "login.", "signin.", "auth.", "sso.", "id."]
        if authPrefixes.contains(where: { finalHost.hasPrefix($0) }) {
            return false
        }
        return finalHost.hasSuffix(".\(requestedHost)")
    }

    private func fetchFromPublicServices(host: String) async -> Data? {
        guard let encodedHost = host.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }

        // Google high-res favicon cache (returns 128px PNG for known sites; reject 16px generic default globe).
        if let googleURL = URL(string: "https://www.google.com/s2/favicons?domain=\(encodedHost)&sz=128"),
           let png = await fetchAndNormalizeImage(from: googleURL, minPixelSize: 24) {
            return png
        }

        // DuckDuckGo icon cache (returns HTTP 404 for unknown hosts instead of a generic placeholder).
        if let ddgURL = URL(string: "https://icons.duckduckgo.com/ip3/\(encodedHost).ico"),
           let png = await fetchAndNormalizeImage(from: ddgURL, minPixelSize: 16) {
            return png
        }

        return nil
    }

    private func fetchAndNormalizeImage(from url: URL, minPixelSize: Int) async -> Data? {
        guard let (data, _) = await fetchData(from: url, maxBytes: Self.maxImageBytes, acceptHTML: false) else {
            return nil
        }
        return Self.normalizeIconPNG(from: data, minPixelSize: minPixelSize)
    }

    private func fetchData(from url: URL, maxBytes: Int, acceptHTML: Bool) async -> (Data, URL?)? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 4.0
        if acceptHTML {
            request.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.1", forHTTPHeaderField: "Accept")
        }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                return nil
            }
            if acceptHTML,
               let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
               !contentType.contains("html") && !contentType.contains("xml") {
                return nil
            }
            if !acceptHTML,
               let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
               contentType.contains("text/html") || contentType.contains("svg") {
                return nil
            }
            var data = Data()
            data.reserveCapacity(min(maxBytes, 16 * 1024))
            for try await byte in bytes {
                data.append(byte)
                if data.count >= maxBytes { break }
            }
            guard !data.isEmpty else { return nil }
            return (data, http.url)
        } catch {
            return nil
        }
    }

    // MARK: - HTML icon link parser

    /// Parses `<link>` tags in HTML `<head>` for icon URLs, ranked from highest quality PNG/touch icons down.
    package static func extractIconURLs(fromHTML html: String, baseURL: URL) -> [URL] {
        let searchRange: Substring
        if let headEnd = html.range(of: "</head>", options: .caseInsensitive) {
            searchRange = html[..<headEnd.upperBound]
        } else {
            searchRange = html.prefix(32_768)
        }

        let headString = String(searchRange)
        guard let tagRegex = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive]) else {
            return []
        }

        struct ScoredLink {
            let url: URL
            let score: Int
        }

        var found: [ScoredLink] = []
        var seen = Set<String>()
        let fullRange = NSRange(headString.startIndex..<headString.endIndex, in: headString)
        for match in tagRegex.matches(in: headString, range: fullRange) {
            guard let range = Range(match.range, in: headString) else { continue }
            let tag = String(headString[range])
            guard let rel = attribute("rel", in: tag)?.lowercased(),
                  let href = attribute("href", in: tag),
                  !href.isEmpty,
                  !href.lowercased().hasPrefix("data:") else { continue }

            let relTokens = Set(rel.split(whereSeparator: { $0.isWhitespace }).map(String.init))
            let isTouchIcon = relTokens.contains("apple-touch-icon") || relTokens.contains("apple-touch-icon-precomposed")
            let isStandardIcon = relTokens.contains("icon")
            guard isTouchIcon || isStandardIcon else { continue }

            let typeAttr = attribute("type", in: tag)?.lowercased() ?? ""
            if typeAttr.contains("svg") || href.lowercased().split(separator: "?").first?.hasSuffix(".svg") == true {
                continue
            }

            guard let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL,
                  let scheme = resolved.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  seen.insert(resolved.absoluteString).inserted else {
                continue
            }

            var score = isTouchIcon ? 100 : 60
            let lowerPath = resolved.path.lowercased()
            if lowerPath.hasSuffix(".png") || typeAttr.contains("png") { score += 20 }
            else if lowerPath.hasSuffix(".webp") || typeAttr.contains("webp") { score += 15 }
            else if lowerPath.hasSuffix(".ico") || typeAttr.contains("icon") { score += 5 }

            if let sizes = attribute("sizes", in: tag)?.lowercased() {
                if let dim = sizes.split(separator: "x").first.flatMap({ Int($0) }) {
                    if (64...256).contains(dim) { score += 35 }
                    else if dim >= 48 { score += 25 }
                    else if dim >= 32 { score += 15 }
                    else if dim >= 16 { score += 5 }
                }
            }
            found.append(ScoredLink(url: resolved, score: score))
        }

        return found.sorted { $0.score > $1.score }.map(\.url)
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "(?:^|\\s)\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'=<>`]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        guard let match = regex.firstMatch(in: tag, range: range) else { return nil }
        for group in 1...3 {
            let groupRange = match.range(at: group)
            if groupRange.location != NSNotFound, let swiftRange = Range(groupRange, in: tag) {
                return String(tag[swiftRange])
            }
        }
        return nil
    }

    // MARK: - Image validation & Retina PNG normalization

    /// Validates raw icon bytes (ICO/PNG/JPEG/WebP), picks the highest-resolution representation,
    /// enforces `minPixelSize`, and outputs a crisp Retina PNG up to 128x128 px (64x64 pt @2x).
    package static func normalizeIconPNG(from rawData: Data, minPixelSize: Int) -> Data? {
        guard let image = NSImage(data: rawData) else { return nil }

        let bestRep = image.representations
            .filter { $0.pixelsWide > 0 && $0.pixelsHigh > 0 }
            .max { ($0.pixelsWide * $0.pixelsHigh) < ($1.pixelsWide * $1.pixelsHigh) }

        let pixelW = bestRep?.pixelsWide ?? Int(image.size.width.rounded())
        let pixelH = bestRep?.pixelsHigh ?? Int(image.size.height.rounded())
        guard pixelW >= minPixelSize, pixelH >= minPixelSize else { return nil }

        var proposedRect = NSRect(x: 0, y: 0, width: pixelW, height: pixelH)
        guard let cgImage = bestRep?.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil)
                ?? image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) else {
            return nil
        }

        let nativeMax = max(cgImage.width, cgImage.height)
        let targetPixels = min(128, max(32, nativeMax))
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetPixels,
            pixelsHigh: targetPixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: bitmap) else {
            return nil
        }

        let cg = ctx.cgContext
        cg.interpolationQuality = .high
        let canvas = CGFloat(targetPixels)
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        let scale = min(canvas / srcW, canvas / srcH)
        let drawW = srcW * scale
        let drawH = srcH * scale
        let dest = CGRect(
            x: (canvas - drawW) / 2,
            y: (canvas - drawH) / 2,
            width: drawW,
            height: drawH
        )
        cg.draw(cgImage, in: dest)
        bitmap.size = NSSize(width: canvas / 2, height: canvas / 2)

        return bitmap.representation(using: .png, properties: [:])
    }
}

/// Thread-safe negative cache tracker so dead domains are not repeatedly re-fetched during a session.
private final class FaviconState: @unchecked Sendable {
    private let lock = NSLock()
    private var failedAt: [String: Date] = [:]

    func isInCooldown(host: String, cooldown: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let timestamp = failedAt[host] else { return false }
        if Date().timeIntervalSince(timestamp) < cooldown {
            return true
        }
        failedAt.removeValue(forKey: host)
        return false
    }

    func recordFailure(host: String) {
        lock.lock()
        defer { lock.unlock() }
        failedAt[host] = Date()
    }

    func clearFailures() {
        lock.lock()
        defer { lock.unlock() }
        failedAt.removeAll()
    }
}
