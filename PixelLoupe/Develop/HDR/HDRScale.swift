import AppKit

/// What marks the HDR half of a histogram or curve: a line at SDR white, a dashed line at each stop above it, and
/// shading over the stops the display can't show.
enum HDRScale {
    /// `range`: how many stops the HDR half covers.
    /// `headroom`: the stops above SDR white the display shows, or nil to leave out the shading. `labels` names the
    /// halves at the bottom; `horizontal` draws the lines across as well, for a curve's outputs.
    static func draw(in rect: CGRect, range: Double, headroom: Double?, labels: Bool, horizontal: Bool = false) {
        func x(_ stops: Double) -> CGFloat { rect.minX + rect.width * HDRTone.fraction(of: HDRTone.maximum(stops: stops), stops: range) }
        func y(_ stops: Double) -> CGFloat { rect.minY + rect.height * HDRTone.fraction(of: HDRTone.maximum(stops: stops), stops: range) }

        if let headroom, headroom < range {
            NSColor.black.withAlphaComponent(0.35).setFill()
            NSRect(x: x(headroom), y: rect.minY, width: rect.maxX - x(headroom), height: rect.height).fill(using: .sourceOver)
        }

        let white = NSBezierPath(), stops = NSBezierPath()
        for stop in 0..<Int(range) {
            let path = stop == 0 ? white : stops
            path.move(to: CGPoint(x: x(Double(stop)), y: rect.minY))
            path.line(to: CGPoint(x: x(Double(stop)), y: rect.maxY))
            if horizontal {
                path.move(to: CGPoint(x: rect.minX, y: y(Double(stop))))
                path.line(to: CGPoint(x: rect.maxX, y: y(Double(stop))))
            }
        }
        NSColor.labelColor.withAlphaComponent(0.6).setStroke()
        white.lineWidth = 1
        white.stroke()
        NSColor.labelColor.withAlphaComponent(0.35).setStroke()
        stops.lineWidth = 1
        stops.setLineDash([3, 3], count: 2, phase: 0)
        stops.stroke()

        guard labels else { return }
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.windowBackgroundColor
        shadow.shadowBlurRadius = 2
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .semibold), .foregroundColor: NSColor.labelColor, .shadow: shadow,
        ]
        // The names are the same in every language.
        for (text, middle) in [("SDR", 0.25), ("HDR", 0.75)] {
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: rect.minX + rect.width * middle - size.width / 2, y: rect.minY + 2), withAttributes: attributes)
        }
    }
}
