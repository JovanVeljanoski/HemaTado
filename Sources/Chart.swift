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
            rebuildLines()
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
    private let blue = color(0x4560bb)
    private(set) var toggles = [NSButton]()
    var outsideEnabled: Bool { toggles[3].state == .on }
    var onLegacyWeather: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let labels = ["Inside temperature", "Humidity", "Heating", "Outside temperature"]
        var x = 0.0
        for (i, width) in [129.0, 81, 76, 142].enumerated() {
            let b = NSButton(title: labels[i], target: self, action: #selector(toggle(_:)))
            b.frame = boxAt(x, 177, width, 25)
            b.tag = i
            b.setButtonType(.pushOnPushOff)
            b.isBordered = false
            b.alignment = .center
            b.wantsLayer = true
            b.layer?.cornerRadius = 9
            b.layer?.borderWidth = 1
            b.setAccessibilityLabel(labels[i])
            b.toolTip =
                i == 3
                ? "Outside temperature from the tado° daily report, when available."
                : "Show or hide " + labels[i].lowercased()
            toggles.append(b)
            addSubview(b)
            x += width + 6
        }
        resetToggles()
    }
    required init?(coder: NSCoder) { fatalError() }

    func resetToggles() {
        let mask = preview ? 7 : prefs.object(forKey: "chartSeries") as? Int ?? 7
        for b in toggles {
            b.state = mask & (1 << b.tag) == 0 ? .off : .on
            style(b)
        }
        rebuildLines()
        needsDisplay = true
    }
    private func style(_ b: NSButton) {
        let c = [coral, sea, color(0xb4452c), blue][b.tag]
        let active = b.state == .on
        b.layer?.backgroundColor = (active ? c.withAlphaComponent(0.09) : paper).cgColor
        b.layer?.borderColor = (active ? c.withAlphaComponent(0.28) : color(0xd7d7d4)).cgColor
        b.image = NSImage(
            systemSymbolName: active ? (b.tag == 2 ? "square.fill" : "minus") : "plus",
            accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 10, weight: .bold))
        b.imagePosition = .imageLeading
        b.imageHugsTitle = true
        b.contentTintColor = active ? c : muted
        b.attributedTitle = NSAttributedString(
            string: b.title, attributes: [.font: font(11.5, .medium), .foregroundColor: active ? ink : muted])
    }
    @objc private func toggle(_ b: NSButton) {
        style(b)
        if !preview {
            let mask = toggles.reduce(0) { $1.state == .on ? $0 | (1 << $1.tag) : $0 }
            prefs.set(mask, forKey: "chartSeries")
        }
        if b.tag == 3 && outsideEnabled && day?.legacyWeather == true { onLegacyWeather?() }
        pointer = nil
        rebuildLines()
        needsDisplay = true
    }

    // Scale samples once when the data or selection changes, never on every mouse move.
    private var room = Line([], span: 2, duration: 1)
    private var rh = Line([], span: 10, duration: 1)
    private func rebuildLines() {
        let duration = day?.duration ?? 1
        room = Line(toggles[0].state == .on ? day?.air ?? [] : [], span: 2, duration: duration)
        rh = Line(toggles[1].state == .on ? day?.rh ?? [] : [], span: 10, duration: duration)
    }

    private struct Line {
        var points: [Double] = []
        var count = 0
        init(_ data: [Double], span: Double, duration: Double) {
            guard !data.isEmpty else { return }
            points = [Double](repeating: 0, count: data.count / 2 * 3 + 2)
            count = Int(ht_plot(data, data.count, duration, span, &points, points.count))
        }
    }

    // A report point can precede the cursor, especially at the live edge of
    // today's graph. Keep the time, markers and interval lookups together.
    private func hoverTime(_ fraction: Double, duration: Double) -> Double {
        let cursor = fraction * duration
        var time = cursor
        var distance = 1000.0
        for line in [room, rh] {
            for i in 0..<line.count {
                let t = line.points[2 + 3 * i] * duration
                if abs(t - cursor) < distance {
                    time = t
                    distance = abs(t - cursor)
                }
            }
        }
        // Weather slots are individual observations, unlike weather intervals.
        if distance == 1000, outsideEnabled, let day {
            for (start, end, _) in day.outside where start == end && abs(start - cursor) < distance {
                time = start
                distance = abs(start - cursor)
            }
        }
        return time.rounded()
    }

    #if SMOKE
        private(set) var hoverText = ""
    #endif

    private func drawReadout(_ fields: [(String, String)]) {
        let size: CGFloat = fields.count == 5 ? 11.5 : 12
        let label = font(size, .regular)
        let value = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        let readout = NSMutableAttributedString(string: "")
        for (name, reading) in fields {
            let gap = readout.length == 0 ? "" : "    "
            let prefix = name.isEmpty ? "" : name + ": "
            readout.append(
                NSAttributedString(
                    string: gap + prefix,
                    attributes: [.font: label, .foregroundColor: NSColor.white.withAlphaComponent(0.78)]))
            readout.append(
                NSAttributedString(
                    string: reading, attributes: [.font: value, .foregroundColor: NSColor.white]))
        }
        let measured = readout.size()
        let width = measured.width + 16 <= plot.width + 8 ? plot.width + 8 : bounds.width
        let bar = boxAt(bounds.midX - width / 2, 152, width, 23)
        paint(bar, ink, 8)
        let scale = min(1, (bar.width - 16) / measured.width)
        #if SMOKE
            hoverText = readout.string
            precondition(scale >= 0.9)
        #endif
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: bar.midX, yBy: bar.midY)
        transform.scale(by: scale)
        transform.concat()
        readout.draw(at: NSPoint(x: -measured.width / 2, y: -measured.height / 2))
        NSGraphicsContext.restoreGraphicsState()
    }

    override func draw(_ dirtyRect: NSRect) {
        func note(_ s: String) { text(s, bounds.midX, 72, font(13), muted, 0.5) }
        guard toggles.contains(where: { $0.state == .on }) else {
            note("Select a label below to show its readings.")
            return
        }
        guard let day else {
            note(message)
            return
        }
        let p = plot
        let len = day.duration
        func px(_ time: Double) -> Double { p.minX + p.width * time / len }
        let heating = toggles[2].state == .on
        let outside = outsideEnabled ? day.outside : []
        let missing = outsideEnabled && outside.isEmpty
        let noWeather =
            day.legacyWeather ? "Outside temperature wasn’t cached." : "No outside temperature for this day."
        guard
            room.count > 0 || rh.count > 0 || !outside.isEmpty
                || (heating && (!day.heat.isEmpty || !day.targets.isEmpty))
        else {
            note(missing ? noWeather : (heating ? "No heating recorded for this day." : message))
            return
        }
        for i in 0...4 { paint(boxAt(p.minX, p.minY + Double(i) * p.height / 4, p.width, 1), rule) }
        if heating {
            for (start, end, level) in day.heat {
                paint(
                    boxAt(px(start), p.minY, px(end) - px(start), p.height),
                    coral.withAlphaComponent(level * bandOpacity))
                paint(
                    boxAt(px(start), p.maxY - 3, px(end) - px(start), 3), coral.withAlphaComponent(level * 0.7))
            }
        }
        for i in 0...4 where pointer == nil {
            let x = i == 4 ? p.maxX : px(Double(i) * 21600)
            text(ticks[i], x, 159, font(11, .medium), muted, 0.5)
        }
        let hover = pointer.map { hoverTime($0, duration: len) }
        var values = [(String, String)]()
        if let hover {
            values.append(("Time", clock.string(from: day.start.addingTimeInterval(hover))))
        }
        var low = room.count > 0 ? room.points[0] : Double.infinity
        var high = room.count > 0 ? room.points[1] : -Double.infinity
        for (_, _, v) in outside {
            low = min(low, v - 1)
            high = max(high, v + 1)
        }
        func axis(_ lo: Double, _ hi: Double, _ c: NSColor, humidityMode: Bool) {
            for i in 0...2 {
                let v = hi - (hi - lo) * Double(i) / 2
                let y = min(p.minY + p.height * Double(i) / 2 - 7, p.maxY - 13)
                text(
                    humidityMode ? humidity(v) : temp(v), humidityMode ? p.maxX + 6 : p.minX - 5,
                    y, font(10.5, .medium), c, humidityMode ? 0 : 1)
            }
        }
        if low < high {
            axis(low, high, outside.isEmpty ? coral : room.count > 0 ? ink : blue, humidityMode: false)
        }
        if rh.count > 0 { axis(rh.points[0], rh.points[1], sea, humidityMode: true) }
        for humidityMode in [false, true] {
            let line = humidityMode ? rh : room
            let n = line.count
            if n == 0 { continue }
            let points = line.points
            let lo = points[0]
            let hi = points[1]
            let c = humidityMode ? sea : coral
            let path = NSBezierPath()
            path.lineWidth = 2
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            var selected: (NSPoint, Double)?
            for i in 0..<n {
                let frac = points[2 + i * 3]
                let value = lo + (hi - lo) * points[3 + i * 3]
                let y = humidityMode ? points[3 + i * 3] : (value - low) / (high - low)
                let pt = NSPoint(x: p.minX + frac * p.width, y: p.maxY - p.height * y)
                if points[4 + i * 3] != 0 { path.move(to: pt) } else { path.line(to: pt) }
                if i == n - 1 || points[7 + i * 3] != 0 {
                    c.setFill()
                    NSBezierPath(ovalIn: boxAt(pt.x - 2.4, pt.y - 2.4, 4.8, 4.8)).fill()
                }
                if let hover, (frac * len).rounded() == hover {
                    selected = (pt, value)
                }
            }
            c.setStroke()
            path.stroke()
            if let (marker, value) = selected {
                c.setFill()
                NSBezierPath(ovalIn: boxAt(marker.x - 4, marker.y - 4, 8, 8)).fill()
                if humidityMode {
                    values.append(("Humidity", humidity(value)))
                } else {
                    values.append((outside.isEmpty ? "Temperature" : "Inside", temp(value)))
                }
            }
        }
        var last: (Double, CGFloat)?
        let path = NSBezierPath()
        path.lineWidth = 2
        path.lineCapStyle = .round
        blue.set()
        for (a, b, v) in outside {
            let y: CGFloat = p.maxY - p.height * (v - low) / (high - low)
            if let (end, prevY) = last, end == a {
                path.move(to: NSPoint(x: px(a), y: prevY))
                path.line(to: NSPoint(x: px(a), y: y))
            }
            path.move(to: NSPoint(x: px(a), y: y))
            path.line(to: NSPoint(x: px(b), y: y))
            if a == b { NSBezierPath(ovalIn: boxAt(px(a) - 3, y - 3, 6, 6)).fill() }
            last = (b, y)
            if let hover, a == b ? hover == a.rounded() : (a <= hover && hover < b) {
                values.append(("Outside", temp(v)))
            }
        }
        path.stroke()
        if let hover {
            paint(boxAt(px(hover), p.minY, 1, p.height), ink.withAlphaComponent(0.3))
            if heating, let target = day.targets.first(where: { $0.0 <= hover && hover < $0.1 }) {
                values.append(("Target", temp(target.2)))
            }
            if values.count == 1 { values.append(("", "No reading")) }
            drawReadout(values)
        } else if missing {
            paint(boxAt(106, 13, 234, 18), paper.withAlphaComponent(0.94), 6)
            text(noWeather, 223, 15, font(11, .medium), muted, 0.5)
        }
    }
}
