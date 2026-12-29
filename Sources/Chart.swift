import AppKit

func color(_ hex: Int) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: 1)
}
let ink = color(0x23282d)
let muted = color(0x666d74)
let coral = color(0xe14b37)
let sea = color(0x007e86)
let rule = color(0xe7e6e1)
let paper = color(0xfaf9f6)
func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
    NSFont.systemFont(ofSize: size, weight: weight)
}
func boxAt(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
    NSRect(x: x, y: y, width: w, height: h)
}
func paint(_ box: NSRect, _ c: NSColor, _ r: CGFloat = 0) {
    c.setFill()
    NSBezierPath(roundedRect: box, xRadius: r, yRadius: r).fill()
}
func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ f: NSFont, _ c: NSColor, _ align: CGFloat = 0) {
    let a: NSAttributedString = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: c])
    a.draw(at: NSPoint(x: x - align * a.size().width, y: y))
}
final class Chart: NSView {
    override var isFlipped: Bool { true }
    private var ticks = [String]()
    private let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()
    private var bandOpacity = 0.17
    var day: Day? {
        didSet {
            pointer = nil
            if let day {
                let cal = calendar
                clock.timeZone = cal.timeZone
                ticks =
                    (0..<4).map { i in
                        let time = day.start.addingTimeInterval(Double(i) * 21600)
                        return String(format: "%02d", cal.component(.hour, from: time))
                    } + ["24"]
                bandOpacity = min(0.45, max(0.05, prefs.object(forKey: "heatBandOpacity") as? Double ?? 0.17))
            }
            needsDisplay = true
        }
    }
    var message = "Loading…" { didSet { needsDisplay = true } }
    var pointer: Double?
    let plot = boxAt(40, 12, 366, 138)
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        )
    }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let next: Double? = plot.contains(p) ? (p.x - plot.minX) / plot.width : nil
        guard next != pointer else { return }
        pointer = next
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        pointer = nil
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let day, !day.air.isEmpty || !day.rh.isEmpty else {
            text(message, bounds.midX, 72, font(13), muted, 0.5)
            return
        }
        let p = plot
        let len = day.duration
        func px(_ time: Double) -> Double { p.minX + p.width * time / len }
        for i in 0...4 { paint(boxAt(p.minX, p.minY + Double(i) * p.height / 4, p.width, 1), rule) }
        for (start, end, level) in day.heat {
            paint(
                boxAt(px(start), p.minY, px(end) - px(start), p.height),
                coral.withAlphaComponent(level * bandOpacity)
            )
            paint(boxAt(px(start), p.maxY - 3, px(end) - px(start), 3), coral.withAlphaComponent(level * 0.7))
        }
        for i in 0...4 {
            let x = i == 4 ? p.maxX : px(Double(i) * 21600)
            text(ticks[i], x, 160, font(11, .medium), muted, 0.5)
        }
        var values = [String]()
        for humidityMode in [false, true] {
            let data = humidityMode ? day.rh : day.air
            let c = humidityMode ? sea : coral
            var points = [Double](repeating: 0, count: data.count / 2 * 3 + 2)
            let n = Int(ht_plot(data, data.count, len, humidityMode ? 10 : 2, &points, points.count))
            if n == 0 { continue }
            let lo = points[0]
            let hi = points[1]
            for i in 0...2 {
                let v = hi - (hi - lo) * Double(i) / 2
                text(
                    humidityMode ? humidity(v) : temp(v), humidityMode ? p.maxX + 8 : p.minX - 8,
                    p.minY + p.height * Double(i) / 2 - 7, font(11, .medium), c, humidityMode ? 0 : 1)
            }
            let path = NSBezierPath()
            path.lineWidth = 2
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            var closest = Double.infinity
            var selected = 0.0
            var marker = NSPoint.zero
            for i in 0..<n {
                let frac = points[2 + i * 3]
                let pt = NSPoint(x: p.minX + frac * p.width, y: p.maxY - p.height * points[3 + i * 3])
                if points[4 + i * 3] != 0 { path.move(to: pt) } else { path.line(to: pt) }
                if i == n - 1 || points[7 + i * 3] != 0 {
                    c.setFill()
                    NSBezierPath(ovalIn: boxAt(pt.x - 2.4, pt.y - 2.4, 4.8, 4.8)).fill()
                }
                if let pointer, abs(frac - pointer) < closest {
                    closest = abs(frac - pointer)
                    marker = pt
                    selected = lo + (hi - lo) * points[3 + i * 3]
                }
            }
            c.setStroke()
            path.stroke()
            if closest * len < 1000 {
                c.setFill()
                NSBezierPath(ovalIn: boxAt(marker.x - 4, marker.y - 4, 8, 8)).fill()
                values.append(humidityMode ? humidity(selected) : temp(selected))
            }
        }
        if let pointer {
            let t = pointer * len
            let x = px(t)
            paint(boxAt(x, p.minY, 1, p.height), ink.withAlphaComponent(0.3))
            if let target = day.targets.first(where: { $0.0 <= t && t < $0.1 }) {
                values.append("Set " + temp(target.2))
            }
            let s =
                clock.string(from: day.start.addingTimeInterval(t)) + "    "
                + (values.isEmpty ? "No reading" : values.joined(separator: "   "))
            paint(boxAt(99, 177, 248, 23), ink, 8)
            text(s, 223, 181, font(12, .medium), .white, 0.5)
        } else {
            text("Temperature", 36, 182, font(12, .medium), ink)
            text("Humidity", 194, 182, font(12, .medium), ink)
            text("Heating", 346, 182, font(12, .medium), ink)
            paint(boxAt(14, 188, 15, 3), coral, 1.5)
            paint(boxAt(172, 188, 15, 3), sea, 1.5)
            paint(boxAt(326, 185, 12, 10), coral.withAlphaComponent(0.3), 2)
        }
    }
}
