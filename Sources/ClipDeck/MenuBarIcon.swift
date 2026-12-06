import AppKit

@MainActor
enum MenuBarIcon {
    static let recording = make(paused: false)
    static let paused = make(paused: true)

    private static func make(paused: Bool) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }

            let card = CGRect(x: -6.2, y: -5.2, width: 12.4, height: 10.4)
            var back = CGAffineTransform(translationX: 7.8, y: 10.3).rotated(by: 0.27)
            var front = CGAffineTransform(translationX: 12, y: 7.2).rotated(by: -0.14)
            let marks = paused
                ? [CGRect(x: -2.4, y: -2.5, width: 1.7, height: 5),
                   CGRect(x: 0.7, y: -2.5, width: 1.7, height: 5)]
                : [CGRect(x: -3.5, y: 0.65, width: 7, height: 1.55),
                   CGRect(x: -3.5, y: -2, width: 5.6, height: 1.55)]

            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / size.width, y: rect.height / size.height)
            context.setFillColor(gray: 0, alpha: 1)

            // Leave a transparent rim where the two cards overlap.
            context.saveGState()
            context.addRect(CGRect(origin: .zero, size: size))
            context.addPath(CGPath(roundedRect: card.insetBy(dx: -1, dy: -1),
                                   cornerWidth: 3.2, cornerHeight: 3.2, transform: &front))
            context.clip(using: .evenOdd)
            context.addPath(CGPath(roundedRect: card, cornerWidth: 2.2, cornerHeight: 2.2, transform: &back))
            context.fillPath()
            context.restoreGState()

            context.addPath(CGPath(roundedRect: card, cornerWidth: 2.2, cornerHeight: 2.2, transform: &front))
            for mark in marks {
                context.addPath(CGPath(roundedRect: mark, cornerWidth: 0.75, cornerHeight: 0.75, transform: &front))
            }
            context.drawPath(using: .eoFill)
            context.restoreGState()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = paused ? "ClipDeck，已暂停记录" : "ClipDeck"
        return image
    }
}
