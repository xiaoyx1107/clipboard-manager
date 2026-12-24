import AppCore
import AppStorage
import AppKit
import SwiftUI

/// Development aid: renders the panel against a throwaway sample database and
/// writes PNGs, so the UI can be checked without screen-recording permission.
/// Activated by the CLIPDECK_PREVIEW_DIR environment variable; never used in
/// normal runs.
@MainActor
public enum PanelPreviewRenderer {
    public static func renderAll(to directory: URL) {
        let fileManager = FileManager.default
        let scratch = fileManager.temporaryDirectory
            .appendingPathComponent("clipdeck-preview-\(UUID().uuidString)", isDirectory: true)
        let previewSuiteName = "com.clipdeck.preview.\(UUID().uuidString)"
        let previewDefaults = UserDefaults(suiteName: previewSuiteName) ?? .standard
        defer {
            UserDefaults.standard.removePersistentDomain(forName: previewSuiteName)
        }
        do {
            try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

            let sample = HistoryViewModel(
                environment: AppEnvironment(store: try ClipStore(directory: scratch), defaults: previewDefaults)
            )
            try seed(store: sample.environment.store)
            sample.refresh()
            seedSampleAppIcons(into: sample.media)
            seedSampleFavicons(into: sample.media)

            let empty = HistoryViewModel(
                environment: AppEnvironment(
                    store: try ClipStore(directory: scratch.appendingPathComponent("empty")),
                    defaults: previewDefaults
                )
            )

            // Same controller instance is fine: the panel is never shown.
            let controller = PanelController(viewModel: sample)
            controller.detachContent()

            // Same size as the live panel: full width, 30% of the screen height.
            let full = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)
            let strip = CGSize(width: min(full.width, 1600), height: full.height * 0.30)
            let narrow = CGSize(width: 1000, height: strip.height)
            let outputs: [(String, PanelThemeStyle, NSAppearance.Name, CGSize, HistoryViewModel)] = [
                ("paste-dark", .paste, .darkAqua, strip, sample),
                ("paste-light", .paste, .aqua, strip, sample),
                ("liquidGlass-dark", .liquidGlass, .darkAqua, strip, sample),
                ("liquidGlass-light", .liquidGlass, .aqua, strip, sample),
                ("minimal-light", .minimal, .aqua, strip, sample),
                ("minimal-dark", .minimal, .darkAqua, strip, sample),
                ("paper-light", .paper, .aqua, strip, sample),
                ("paper-dark", .paper, .darkAqua, strip, sample),
                ("midnight-dark", .midnight, .darkAqua, strip, sample),
                ("small-paste-dark", .paste, .darkAqua, narrow, sample),
                ("empty-paste-dark", .paste, .darkAqua, strip, empty),
            ]
            for (index, entry) in outputs.enumerated() {
                let (label, theme, appearanceName, size, vm) = entry
                vm.environment.preferences.panelAppearance.selectTheme(theme)
                vm.environment.preferences.panelAppearance.appearanceMode = appearanceName == .darkAqua ? .dark : .light
                vm.searchExpanded = label == "small-paste-dark"
                let dark = appearanceName == .darkAqua
                let background = vm.environment.preferences.panelAppearance
                let backdrop = dark
                    ? [Color(red: 0.18, green: 0.22, blue: 0.32), Color(white: 0.14), Color(red: 0.24, green: 0.18, blue: 0.28)]
                    : [Color(red: 0.88, green: 0.91, blue: 0.97), Color(white: 0.93), Color(red: 0.95, green: 0.88, blue: 0.82)]
                let shape = RoundedRectangle(cornerRadius: theme.panelCornerRadius, style: .continuous)
                let border = Color(nsColor: theme.panelBorderColor(dark: dark, increaseContrast: false))
                let view = HistoryView(viewModel: vm, panelController: controller)
                    .background(shape.fill(Color(nsColor: background.tint)))
                    .background(shape.fill(LinearGradient(colors: backdrop, startPoint: .leading, endPoint: .trailing)))
                    .overlay(shape.strokeBorder(border, lineWidth: 0.75))
                    .padding(PanelController.margin)
                    .background(Color(white: dark ? 0.16 : 0.78))
                guard let png = render(view, size: size, appearance: appearanceName) else {
                    FileHandle.standardError.write("render failed: \(label)\n".data(using: .utf8)!)
                    continue
                }
                let url = directory.appendingPathComponent("\(index)-\(label).png")
                try png.write(to: url)
                print("wrote \(url.path)")
            }

            // Also render the Settings → 外观 theme gallery for visual inspection.
            sample.environment.preferences.panelAppearance.selectTheme(.paste)
            let settingsVM = SettingsViewModel(environment: sample.environment)
            settingsVM.selectedTab = .appearance
            let settingsSize = CGSize(width: 520, height: SettingsTab.appearance.preferredHeight)
            for (suffix, appearanceName, mode) in [("settings-appearance-dark", NSAppearance.Name.darkAqua, ThemeAppearanceMode.dark),
                                                   ("settings-appearance-light", NSAppearance.Name.aqua, ThemeAppearanceMode.light)] {
                sample.environment.preferences.panelAppearance.appearanceMode = mode
                if let png = render(SettingsView(settings: settingsVM), size: settingsSize, appearance: appearanceName) {
                    let url = directory.appendingPathComponent("\(suffix).png")
                    try png.write(to: url)
                    print("wrote \(url.path)")
                }
            }

            try? fileManager.removeItem(at: scratch)
        } catch {
            FileHandle.standardError.write("preview error: \(error)\n".data(using: .utf8)!)
        }
    }

    private static func render<V: View>(_ view: V, size: CGSize, appearance: NSAppearance.Name) -> Data? {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.appearance = NSAppearance(named: appearance)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // On screen (but far off any display) so controls render in active state.
        window.orderFrontRegardless()
        host.frame = NSRect(origin: .zero, size: size)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        host.layoutSubtreeIfNeeded()

        let scale = window.backingScaleFactor
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            window.close()
            return nil
        }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: scale, y: scale)
        host.displayIgnoringOpacity(host.bounds, in: context)
        NSGraphicsContext.restoreGraphicsState()
        window.close()
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - Sample data

    private static func seed(store: ClipStore) throws {
        func add(_ type: ClipContentType, _ text: String, preview: String? = nil,
                 app: String, name: String, payload: Data? = nil, ext: String? = nil, uti: String? = nil) throws -> ClipItemDTO {
            try store.recordItem(ClipStore.NewItem(
                type: type, plainText: text, previewText: preview ?? String(text.prefix(500)),
                payload: payload, payloadExtension: ext, uti: uti,
                sourceBundleID: app, sourceAppName: name
            ))
        }

        // Created oldest-first so the first card in the strip is the newest.
        _ = try add(.text, "项目周报请在每周五下午 5 点前提交到共享盘，模板见附件。", app: "com.tencent.xinWeChat", name: "微信")
        let multi = try add(.fileURL, "/Users/demo/Documents/合同扫描件_01.pdf\n/Users/demo/Documents/合同扫描件_02.pdf\n/Users/demo/Documents/报价明细.xlsx",
                            preview: "合同扫描件_01.pdf", app: "com.apple.finder", name: "访达", uti: "public.file-url")
        let pinned = try add(.text, "会议室预订：每周三 14:00 – 15:00，A 栋 3 楼「启明」", app: "com.apple.Notes", name: "备忘录")
        _ = try add(.link, "https://github.com/apple/swift-evolution/blob/main/proposals/0402-move-consumption-checking.md",
                     app: "com.google.Chrome", name: "Google Chrome")
        _ = try add(.text, "138 0013 8000", app: "com.apple.MobileSMS", name: "信息")
        _ = try add(.text, """
        周一：整理需求文档，和设计确认首页改版方向
        周二：接口联调，把登录流程跑通
        周三：代码评审，合并上次的 PR
        周四：修 bug，回归测试支付模块
        周五：发布预发，准备下周的排期
        周六：休息
        """, app: "com.apple.Notes", name: "备忘录")
        _ = try add(.text, """
        func moveSelection(by distance: Int) {
            guard !items.isEmpty else { return }
            let index = items.firstIndex { $0.id == selectedID } ?? 0
            selectedID = items[min(max(index + distance, 0), items.count - 1)].id
        }
        """, app: "com.apple.dt.Xcode", name: "Xcode")
        _ = try add(.fileURL, "/Users/demo/Documents/2026 报价单.xlsx", preview: "2026 报价单.xlsx",
                    app: "com.apple.finder", name: "访达", uti: "public.file-url")
        if let png = samplePNG(size: CGSize(width: 640, height: 400)) {
            _ = try add(.image, "", preview: "图片 640 × 400", app: "com.apple.Preview", name: "预览",
                        payload: png, ext: "png", uti: "public.png")
        }
        _ = try add(.link, "https://dash.cloudflare.com/0665b14d1bcb76272d2d8a434990e9a/workers/services/view/qdii/production",
                    app: "com.google.Chrome", name: "Google Chrome")
        _ = try add(.link, "https://colab.research.google.com/drive/1E0ZLbK3_NiqF8wDEbDj6aVvVWLd1xu7D?authuser=3#scrollTo=c02",
                    app: "com.google.Chrome", name: "Google Chrome")
        _ = try add(.link, "https://github.com/l0ng-ai/openidea/releases",
                    app: "com.google.Chrome", name: "Google Chrome")
        _ = try add(.color, "#0A84FF", app: "com.sketchapp.xcode", name: "Sketch")
        _ = try add(.link, "https://developer.apple.com/documentation/swiftui/view/fetchrequest(animate:transaction:)-7wijo",
                    app: "com.apple.Safari", name: "Safari")
        let latest = try add(.text, "明天上午 10 点开会，记得带上上季度的数据报告和客户名单。", app: "com.tencent.xinWeChat", name: "微信")
        // A very wide screenshot, as the newest item: it used to spill out of its card.
        if let png = samplePNG(size: CGSize(width: 1920, height: 367)) {
            _ = try add(.image, "", preview: "图片 1920 × 367", app: "com.wiheads.paste", name: "Paste",
                        payload: png, ext: "png", uti: "public.png")
        }

        let board = store.createCollection(name: "收藏")
        store.pin(itemID: pinned.id, to: board.id)
        store.pin(itemID: multi.id, to: board.id)
        store.pin(itemID: latest.id, to: board.id)
    }

    /// Populates crisp synthetic macOS-style app icons when offscreen sandboxing blocks system app icon lookup.
    private static func seedSampleAppIcons(into media: MediaLoader) {
        let specs: [(String, CGFloat, String, NSColor, NSColor)] = [
            ("com.wiheads.paste", 1.0 / 12.0, "doc.on.clipboard.fill", NSColor(srgbRed: 1.0, green: 0.62, blue: 0.12, alpha: 1), NSColor(srgbRed: 0.90, green: 0.36, blue: 0.08, alpha: 1)),
            ("com.tencent.xinWeChat", 4.0 / 12.0, "message.fill", NSColor(srgbRed: 0.24, green: 0.80, blue: 0.38, alpha: 1), NSColor(srgbRed: 0.08, green: 0.62, blue: 0.26, alpha: 1)),
            ("com.apple.Safari", 6.0 / 12.0, "safari.fill", NSColor(srgbRed: 0.20, green: 0.72, blue: 0.98, alpha: 1), NSColor(srgbRed: 0.08, green: 0.44, blue: 0.92, alpha: 1)),
            ("com.sketchapp.xcode", 2.0 / 12.0, "diamond.fill", NSColor(srgbRed: 1.0, green: 0.82, blue: 0.16, alpha: 1), NSColor(srgbRed: 0.95, green: 0.58, blue: 0.04, alpha: 1)),
            ("com.apple.Preview", 0.0 / 12.0, "photo.fill", NSColor(srgbRed: 0.95, green: 0.36, blue: 0.42, alpha: 1), NSColor(srgbRed: 0.78, green: 0.18, blue: 0.28, alpha: 1)),
            ("com.apple.finder", 7.0 / 12.0, "folder.fill", NSColor(srgbRed: 0.26, green: 0.62, blue: 1.0, alpha: 1), NSColor(srgbRed: 0.10, green: 0.40, blue: 0.88, alpha: 1)),
            ("com.apple.dt.Xcode", 7.0 / 12.0, "hammer.fill", NSColor(srgbRed: 0.18, green: 0.56, blue: 0.98, alpha: 1), NSColor(srgbRed: 0.12, green: 0.32, blue: 0.82, alpha: 1)),
            ("com.google.Chrome", 2.0 / 12.0, "globe", NSColor(srgbRed: 1.0, green: 0.80, blue: 0.14, alpha: 1), NSColor(srgbRed: 0.94, green: 0.58, blue: 0.05, alpha: 1)),
            ("com.apple.Notes", 2.0 / 12.0, "note.text", NSColor(srgbRed: 0.99, green: 0.80, blue: 0.18, alpha: 1), NSColor(srgbRed: 0.90, green: 0.64, blue: 0.06, alpha: 1)),
            ("com.apple.MobileSMS", 3.0 / 12.0, "bubble.left.fill", NSColor(srgbRed: 0.30, green: 0.85, blue: 0.42, alpha: 1), NSColor(srgbRed: 0.14, green: 0.68, blue: 0.26, alpha: 1)),
        ]
        for (bundleID, hue, symbol, top, bottom) in specs {
            let slot = media.sourceIconSlot(forBundleID: bundleID)
            slot.sourceHue = hue
            slot.image = makeSampleAppIcon(symbol: symbol, top: top, bottom: bottom)
        }
    }

    private static func seedSampleFavicons(into media: MediaLoader) {
        // 1. Opaque full-bleed app-style icon (Apple Developer)
        let appleIcon = makeFullBleedSampleFavicon(
            symbol: "swift",
            top: NSColor(srgbRed: 0.98, green: 0.42, blue: 0.22, alpha: 1),
            bottom: NSColor(srgbRed: 0.88, green: 0.22, blue: 0.14, alpha: 1)
        )
        let appleSlot = media.faviconSlot(forHost: "developer.apple.com")
        appleSlot.faviconStyle = FaviconService.analyzeVisualStyle(of: appleIcon)
        appleSlot.image = appleIcon

        // 2. Transparent colorful logo (Google Colab orange infinity / CO)
        let colabIcon = makeTransparentSymbolFavicon(
            symbol: "infinity",
            color: NSColor(srgbRed: 0.98, green: 0.62, blue: 0.08, alpha: 1)
        )
        let colabSlot = media.faviconSlot(forHost: "colab.research.google.com")
        colabSlot.faviconStyle = FaviconService.analyzeVisualStyle(of: colabIcon)
        colabSlot.image = colabIcon

        // 3. Transparent colorful logo (Cloudflare orange cloud)
        let cfIcon = makeTransparentSymbolFavicon(
            symbol: "cloud.fill",
            color: NSColor(srgbRed: 0.96, green: 0.50, blue: 0.12, alpha: 1)
        )
        let cfSlot = media.faviconSlot(forHost: "dash.cloudflare.com")
        cfSlot.faviconStyle = FaviconService.analyzeVisualStyle(of: cfIcon)
        cfSlot.image = cfIcon

        // 4. Transparent dark monochrome logo (GitHub black icon -> triggers automatic light backing in Dark mode)
        let ghIcon = makeTransparentSymbolFavicon(
            symbol: "chevron.left.forwardslash.chevron.right",
            color: NSColor(srgbRed: 0.09, green: 0.10, blue: 0.12, alpha: 1)
        )
        let ghSlot = media.faviconSlot(forHost: "github.com")
        ghSlot.faviconStyle = FaviconService.analyzeVisualStyle(of: ghIcon)
        ghSlot.image = ghIcon
    }

    private static func makeFullBleedSampleFavicon(symbol: String, top: NSColor, bottom: NSColor) -> NSImage {
        let size = NSSize(width: 128, height: 128)
        let image = NSImage(size: size)
        image.lockFocus()
        let rect = NSRect(origin: .zero, size: size)
        NSGradient(starting: top, ending: bottom)?.draw(in: rect, angle: -90)
        if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 56, weight: .semibold)
                .applying(.init(hierarchicalColor: .white))
            if let tinted = sym.withSymbolConfiguration(config) {
                let s = tinted.size
                tinted.draw(in: NSRect(x: (size.width - s.width) / 2, y: (size.height - s.height) / 2, width: s.width, height: s.height))
            }
        }
        image.unlockFocus()
        return image
    }

    private static func makeTransparentSymbolFavicon(symbol: String, color: NSColor) -> NSImage {
        let size = NSSize(width: 128, height: 128)
        let image = NSImage(size: size)
        image.lockFocus()
        if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 74, weight: .bold)
                .applying(.init(hierarchicalColor: color))
            if let tinted = sym.withSymbolConfiguration(config) {
                let s = tinted.size
                tinted.draw(in: NSRect(x: (size.width - s.width) / 2, y: (size.height - s.height) / 2, width: s.width, height: s.height))
            }
        }
        image.unlockFocus()
        return image
    }

    private static func makeSampleAppIcon(symbol: String, top: NSColor, bottom: NSColor) -> NSImage {
        let size = NSSize(width: 88, height: 88)
        let image = NSImage(size: size)
        image.lockFocus()
        let iconRect = NSRect(x: 6, y: 6, width: 76, height: 76)
        let path = NSBezierPath(roundedRect: iconRect, xRadius: 18, yRadius: 18)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSGradient(starting: top, ending: bottom)?.draw(in: iconRect, angle: -90)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(0.28).setStroke()
        path.lineWidth = 1.5
        path.stroke()
        if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 34, weight: .semibold)
                .applying(.init(hierarchicalColor: .white))
            if let tinted = sym.withSymbolConfiguration(config) {
                let s = tinted.size
                let target = NSRect(x: (size.width - s.width) / 2, y: (size.height - s.height) / 2, width: s.width, height: s.height)
                tinted.draw(in: target)
            }
        }
        image.unlockFocus()
        return image
    }

    // MARK: - Navigation benchmark

    /// Development aid: times keyboard-style selection changes over a 500-item
    /// sample in a strip the size of the live panel. `CLIPDECK_BENCHMARK=1`.
    /// Timing runs in a task on the main run loop, exactly like live key presses.
    @MainActor
    public static func benchmark() {
        let fileManager = FileManager.default
        let scratch = fileManager.temporaryDirectory
            .appendingPathComponent("clipdeck-bench-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
            let sample = HistoryViewModel(environment: AppEnvironment(store: try ClipStore(directory: scratch)))
            try seedBenchmark(store: sample.environment.store, count: 500)
            sample.refresh()

            // The panel is never shown; the controller only receives callbacks.
            let controller = PanelController(viewModel: sample)
            controller.detachContent()
            let full = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)
            let size = CGSize(width: min(full.width, 1920), height: full.height * 0.30)
            let host = NSHostingView(rootView: HistoryView(viewModel: sample, panelController: controller))
            let window = NSWindow(
                contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: size),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            host.frame = NSRect(origin: .zero, size: size)
            Task { await runBenchmark(sample: sample, host: host, window: window, scratch: scratch) }
        } catch {
            FileHandle.standardError.write("benchmark error: \(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }

    private static func runBenchmark(sample: HistoryViewModel, host: NSHostingView<HistoryView>,
                                    window: NSWindow, scratch: URL) async {
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let layout = host.rootView.panelController.layout
        print("size \(Int(host.bounds.width))x\(Int(host.bounds.height)), visible cards \(layout.visibleCards), items \(sample.items.count)")

        // A 1 ms timer on the main thread: the longest gap between ticks after
        // a step, plus the main thread's own CPU time for the step. The gap
        // alone overstates a stall while an animation is running (display link
        // callbacks starve the timer), the CPU time does not.
        let log = TickLog()
        let tick = Timer(timeInterval: 0.001, repeats: true) { _ in log.tick() }
        RunLoop.main.add(tick, forMode: .common)
        try? await Task.sleep(nanoseconds: 200_000_000)
        let tickNoise = log.gaps.max() ?? 0

        func measure(_ label: String, steps: Int, step: (Int) -> Void) async {
            var stalls: [Double] = [], cpu: [Double] = [], firstFrame: [Double] = []
            let rendersBefore = HistoryView.renderCount
            let scrollsBefore = HistoryView.scrollCount
            for index in 0..<steps {
                log.gaps.removeAll(keepingCapacity: true)
                log.reset()
                let cpuBefore = MainThreadClock.cpuTime()
                step(index)
                // CPU used by the first display frame of the step (the new card
                // is created here) versus by the whole step.
                try? await Task.sleep(nanoseconds: 16_000_000)
                let early = (MainThreadClock.cpuTime() - cpuBefore) * 1000
                try? await Task.sleep(nanoseconds: 234_000_000)
                let elapsed = (MainThreadClock.cpuTime() - cpuBefore) * 1000
                stalls.append(log.gaps.max() ?? 0)
                cpu.append(elapsed)
                firstFrame.append(early)
            }
            let renders = HistoryView.renderCount - rendersBefore
            let scrolls = HistoryView.scrollCount - scrollsBefore
            print("\(label): main-thread CPU ms per step [\(stats(cpu))] | first 16 ms [\(stats(firstFrame))] | longest timer gap ms [\(stats(stalls))] | whole-panel re-renders \(renders), scrolls \(scrolls)")
        }

        func report() {
            var real = "no scroll view"
            if let scroll = findScrollView(in: host) {
                let x = Int(scroll.contentView.bounds.minX)
                let width = Int(scroll.contentView.bounds.width)
                let document = Int(scroll.documentView?.frame.width ?? 0)
                real = "scroll x \(x), viewport \(width), document \(document)"
            }
            let selected = sample.items.firstIndex { $0.id == sample.selectedID } ?? -1
            print("   after phase: \(real), selected index \(selected)")
        }

        await measure("right one card x30", steps: 30) { _ in
            sample.moveSelection(by: 1)
        }
        await report()
        await measure("left/right between two cards x40", steps: 40) { step in
            sample.moveSelection(by: step % 2 == 0 ? -1 : 1)
        }
        await report()
        await measure("left one card x30", steps: 30) { _ in
            sample.moveSelection(by: -1)
        }
        await report()
        print("timer noise \(String(format: "%.1f", tickNoise)) ms")

        // Start at the viewport edge and sample the scroll position after each press.
        sample.moveSelection(by: layout.visibleCards - 1)
        var trace: [String] = []
        for _ in 0..<4 {
            sample.moveSelection(by: 1)
            var samples: [String] = []
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 30_000_000)
                let x = findScrollView(in: host).map { Int($0.contentView.bounds.minX) } ?? -1
                samples.append("\(x)")
            }
            trace.append("sel \(sample.items.firstIndex { $0.id == sample.selectedID } ?? -1): " + samples.joined(separator: " "))
        }
        print("trace: " + trace.joined(separator: " | "))
        window.close()
        try? FileManager.default.removeItem(at: scratch)
        exit(0)
    }

    /// CPU time (user + system) the main thread has used so far.
    private enum MainThreadClock {
        static func cpuTime() -> TimeInterval {
            var info = thread_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                    thread_info(mach_thread_self(), thread_flavor_t(THREAD_BASIC_INFO), intPointer, &count)
                }
            }
            guard result == KERN_SUCCESS else { return 0 }
            let user = info.user_time, system = info.system_time
            return TimeInterval(user.seconds) + TimeInterval(user.microseconds) / 1_000_000
                + TimeInterval(system.seconds) + TimeInterval(system.microseconds) / 1_000_000
        }
    }

    /// Records the gaps between timer ticks; a plain class so the timer's
    /// block and the benchmark share it.
    private final class TickLog {
        var gaps: [Double] = []
        private var last = CFAbsoluteTimeGetCurrent()
        func reset() { last = CFAbsoluteTimeGetCurrent() }
        func tick() {
            let now = CFAbsoluteTimeGetCurrent()
            gaps.append((now - last) * 1000)
            last = now
        }
    }

    private static func stats(_ values: [Double]) -> String {
        let sorted = values.sorted()
        let average = values.reduce(0, +) / Double(values.count)
        let p50 = sorted[sorted.count / 2]
        let p90 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.9))]
        let max = sorted.last ?? 0
        return String(format: "avg %.1f  p50 %.1f  p90 %.1f  max %.1f", average, p50, p90, max)
    }

    /// The scroll view SwiftUI puts under the card strip, for the benchmark's report.
    private static func findScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for sub in view.subviews { if let found = findScrollView(in: sub) { return found } }
        return nil
    }

    private static func seedBenchmark(store: ClipStore, count: Int) throws {
        let apps = [("com.tencent.xinWeChat", "微信"), ("com.google.Chrome", "Google Chrome"), ("com.apple.finder", "访达")]
        let screenshot = samplePNG(size: CGSize(width: 1920, height: 1080))
        // Created oldest-first so the first card is the newest.
        for offset in 0..<count {
            let app = apps[offset % apps.count]
            let text = "第 \(offset) 条\n周一：整理需求文档，和设计确认首页改版方向\n周二：接口联调，把登录流程跑通\n周三：代码评审，合并上次的 PR"
            let new: ClipStore.NewItem
            switch offset % 5 {
            case 0:
                new = ClipStore.NewItem(
                    type: .image, plainText: "", previewText: "图片 1920 x 1080", payload: screenshot,
                    payloadExtension: "png", uti: "public.png", sourceBundleID: app.0, sourceAppName: app.1)
            case 1:
                let url = "https://developer.apple.com/documentation/swiftui/view/task(id:priority:_:)-\(offset)"
                new = ClipStore.NewItem(type: .link, plainText: url, previewText: url,
                                        sourceBundleID: app.0, sourceAppName: app.1)
            case 2:
                let path = "/Users/demo/Documents/2026 报价单_\(offset).xlsx"
                new = ClipStore.NewItem(type: .fileURL, plainText: path, previewText: "2026 报价单_\(offset).xlsx",
                                        uti: "public.file-url", sourceBundleID: app.0, sourceAppName: app.1)
            default:
                new = ClipStore.NewItem(type: .text, plainText: text, previewText: text,
                                        sourceBundleID: app.0, sourceAppName: app.1)
            }
            try store.recordItem(new)
        }
    }

    private static func samplePNG(size: CGSize) -> Data? {
        let image = NSImage(size: size)
        image.lockFocus()
        NSGradient(colors: [
            NSColor(calibratedRed: 0.16, green: 0.42, blue: 0.90, alpha: 1),
            NSColor(calibratedRed: 0.96, green: 0.48, blue: 0.60, alpha: 1),
        ])?.draw(in: NSRect(origin: .zero, size: size), angle: -35)
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: size.width / 2 - 90, y: size.height / 2 - 35, width: 180, height: 70), xRadius: 18, yRadius: 18).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
