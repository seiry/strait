import AppKit

/// The menu bar glyph: a laptop and a monitor with the pointer's path crossing the gap between them,
/// drawn as a template image so it follows the menu bar's appearance.
enum StatusIcon {
    enum State {
        case active, disabled, needsAccess
    }

    static let size = NSSize(width: 24, height: 16)

    static func image(_ state: State) -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            draw(state)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Strait"
        return image
    }

    private static func draw(_ state: State) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setAlpha(state == .disabled ? 0.45 : 1)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { context.endTransparencyLayer() }
        NSColor.black.set()

        let laptop = NSBezierPath(roundedRect: NSRect(x: 1.6, y: 8.0, width: 7.4, height: 4.6), xRadius: 1.1, yRadius: 1.1)
        laptop.lineWidth = 1.3
        laptop.stroke()
        NSBezierPath(roundedRect: NSRect(x: 0.4, y: 13.3, width: 9.8, height: 1.4), xRadius: 0.7, yRadius: 0.7).fill()

        let monitor = NSBezierPath(roundedRect: NSRect(x: 11.6, y: 5.0, width: 11.6, height: 7.0), xRadius: 1.4, yRadius: 1.4)
        monitor.lineWidth = 1.3
        monitor.stroke()
        NSBezierPath(rect: NSRect(x: 16.75, y: 12.0, width: 1.3, height: 1.8)).fill()
        NSBezierPath(roundedRect: NSRect(x: 14.6, y: 13.4, width: 5.6, height: 1.3), xRadius: 0.65, yRadius: 0.65).fill()

        switch state {
        case .active:
            let hop = NSBezierPath()
            hop.move(to: NSPoint(x: 5.3, y: 6.4))
            hop.curve(to: NSPoint(x: 15.6, y: 3.2), controlPoint1: NSPoint(x: 6.6, y: 1.2), controlPoint2: NSPoint(x: 12.4, y: 0.2))
            hop.lineWidth = 1.4
            hop.lineCapStyle = .round
            hop.stroke()
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 17.5, y: 5.0))
            arrow.line(to: NSPoint(x: 14.3, y: 4.3))
            arrow.line(to: NSPoint(x: 16.6, y: 1.8))
            arrow.close()
            arrow.lineJoinStyle = .round
            arrow.lineWidth = 0.6
            arrow.fill()
            arrow.stroke()
        case .disabled:
            break
        case .needsAccess:
            NSBezierPath(roundedRect: NSRect(x: 16.65, y: 6.2, width: 1.5, height: 3.2), xRadius: 0.75, yRadius: 0.75).fill()
            NSBezierPath(ovalIn: NSRect(x: 16.65, y: 9.9, width: 1.5, height: 1.5)).fill()
        }
    }
}
