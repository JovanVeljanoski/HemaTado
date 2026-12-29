import AppKit
import UserNotifications

class Surface: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { paint(bounds, paper) }
    func label(
        _ value: String, _ box: NSRect, _ f: NSFont, _ c: NSColor = ink, _ align: NSTextAlignment = .left
    ) -> NSTextField {
        let v = NSTextField(labelWithString: value)
        v.frame = box
        v.font = f
        v.textColor = c
        v.alignment = align
        v.lineBreakMode = .byTruncatingTail
        addSubview(v)
        return v
    }
    @discardableResult
    func button(
        _ title: String, _ symbol: String?, _ box: NSRect, _ target: AnyObject, _ action: Selector,
        _ fill: NSColor? = nil
    ) -> NSButton {
        let b = NSButton(title: title, target: target, action: action)
        b.frame = box
        b.isBordered = false
        b.font = font(14, .semibold)
        if let symbol {
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: box.width > 38 ? 16 : 14, weight: .semibold))
            b.imagePosition = .imageOnly
            b.toolTip = title
        }
        b.contentTintColor = fill == ink ? .white : ink
        if let fill {
            b.wantsLayer = true
            b.layer?.backgroundColor = fill.cgColor
            b.layer?.cornerRadius = min(13, box.height / 2)
            if symbol == nil {
                b.attributedTitle = NSAttributedString(
                    string: title,
                    attributes: [
                        .font: font(14, .semibold), .foregroundColor: fill == ink ? NSColor.white : ink,
                    ])
            }
        }
        b.setAccessibilityLabel(title)
        addSubview(b)
        return b
    }
}
final class Dashboard: Surface {
    var standby = false { didSet { if standby != oldValue { needsDisplay = true } } }
    var lit = false { didSet { if lit != oldValue { needsDisplay = true } } }
    var welcome = false { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if welcome {
            mark(boxAt(212, 93, 76, 76))
            text("HemaTado", 250, 192, font(34, .bold), ink, 0.5)
            text("Your rooms, right here on your Mac.", 250, 244, font(16), muted, 0.5)
            text("Sign in securely in your browser.", 250, 364, font(13), muted, 0.5)
            let path = NSBezierPath()
            for i in 0...500 {
                let x = Double(i)
                let y = 517 + cos(x / 53) * 21 + sin(x / 26) * 6
                if i == 0 { path.move(to: .init(x: x, y: y)) } else { path.line(to: .init(x: x, y: y)) }
            }
            path.lineWidth = 2
            coral.setStroke()
            path.stroke()
            path.line(to: .init(x: 500, y: 600))
            path.line(to: .init(x: 0, y: 600))
            path.close()
            coral.withAlphaComponent(0.055).setFill()
            path.fill()
            return
        }
        paint(boxAt(27, 65, 446, 1), rule)
        text("Room temperature", 28, 88, font(14, .medium), muted)
        if lit { paint(boxAt(175, 88, 17, 17), color(0xd1f3de), 8.5) }
        paint(boxAt(179, 92, 9, 9), lit ? color(0x16a263) : color(0xc5c8c8), 4.5)
        text("Humidity", 316, 88, font(14, .medium), muted)
        paint(boxAt(283, 95, 1, 84), rule)
        paint(boxAt(26, 209, 448, 80), .white, 18)
        NSBezierPath(roundedRect: boxAt(26, 209, 448, 80), xRadius: 18, yRadius: 18).stroke(with: rule)
        text(standby ? "Next target" : "Set to", 46, 223, font(12, .medium), muted)
        paint(boxAt(27, 330, 446, 1), rule)
    }
}
extension NSBezierPath {
    func stroke(with c: NSColor) {
        c.setStroke()
        stroke()
    }
}
func mark(_ box: NSRect) {
    NSGraphicsContext.saveGraphicsState()
    let t = NSAffineTransform()
    t.translateX(by: box.minX, yBy: box.minY)
    t.scale(by: box.width / 100)
    t.concat()
    paint(boxAt(0, 0, 100, 100), coral, 24)
    let path = NSBezierPath()
    path.move(to: NSPoint(x: 50, y: 12))
    path.curve(
        to: NSPoint(x: 81, y: 56), controlPoint1: NSPoint(x: 56, y: 22), controlPoint2: NSPoint(x: 81, y: 37))
    path.curve(
        to: NSPoint(x: 19, y: 56), controlPoint1: NSPoint(x: 81, y: 97), controlPoint2: NSPoint(x: 19, y: 97))
    path.curve(
        to: NSPoint(x: 50, y: 12), controlPoint1: NSPoint(x: 19, y: 37), controlPoint2: NSPoint(x: 44, y: 22))
    NSColor.white.setFill()
    path.fill()
    paint(boxAt(45.5, 34, 9, 30), coral, 4.5)
    coral.setFill()
    NSBezierPath(ovalIn: boxAt(39, 53, 22, 22)).fill()
    NSGraphicsContext.restoreGraphicsState()
}
final class Settings: Surface {
    let labels = ["Temperature below", "Temperature above", "Humidity below", "Humidity above"]
    var checks = [NSButton](), numbers = [NSTextField](), steps = [NSStepper]()
    var bridgeUnavailable = false
    var pairButton: NSButton!, info: NSTextField!, logout: NSButton!
    var settingsChanged: (() -> Void)?
    var enabled: Int64 { Int64(prefs.integer(forKey: "alarms")) }
    var limits: [Int64] {
        guard let numbers = prefs.array(forKey: "limits") as? [NSNumber], numbers.count == 4 else {
            return [180, 250, 350, 650]
        }
        return numbers.map { $0.int64Value }
    }
    func setup(_ app: App) {
        _ = label("Alerts", boxAt(26, 15, 200, 30), font(22, .bold))
        _ = label(
            "For all rooms while HemaTado is open and your Mac is awake.", boxAt(26, 50, 454, 24), font(13),
            muted)
        for i in 0...3 {
            let y = 87 + 42 * Double(i)
            let b = NSButton(checkboxWithTitle: labels[i], target: self, action: #selector(changed(_:)))
            b.frame = boxAt(26, y, 230, 25)
            b.font = font(14)
            b.tag = i
            b.state = (enabled & (1 << i)) != 0 ? .on : .off
            addSubview(b)
            checks.append(b)
            let s = NSStepper(frame: boxAt(448, y - 2, 20, 30))
            s.minValue = i < 2 ? -10 : 0
            s.maxValue = i < 2 ? 45 : 100
            s.increment = i < 2 ? 0.5 : 1
            s.doubleValue = Double(limits[i]) / 10
            s.valueWraps = false
            s.target = self
            s.action = #selector(changed(_:))
            s.tag = i
            addSubview(s)
            steps.append(s)
            numbers.append(label("", boxAt(335, y + 3, 100, 23), font(15, .semibold), ink, .right))
        }
        _ = label("Local bridge", boxAt(26, 273, 250, 28), font(20, .bold))
        _ = label(
            "Optional. Pair at home to use your bridge for live readings.", boxAt(26, 307, 455, 24), font(13),
            muted)
        pairButton = button("Pair bridge…", nil, boxAt(26, 342, 153, 36), app, #selector(App.pair), .white)
        logout = button("Sign out", nil, boxAt(363, 342, 108, 36), app, #selector(App.signOut), .white)
        info = label("", boxAt(26, 395, 450, 49), font(13), muted)
        info.maximumNumberOfLines = 2
        info.lineBreakMode = .byWordWrapping
        button("Done", nil, boxAt(362, 459, 109, 38), app, #selector(App.done), ink).keyEquivalent = "\r"
        redraw()
    }
    func reset() {
        for i in 0...3 {
            checks[i].state = .off
            steps[i].doubleValue = Double(limits[i]) / 10
        }
        redraw()
    }
    func redraw() {
        for i in 0...3 {
            let v = steps[i].doubleValue
            numbers[i].stringValue = i < 2 ? temp(v) + "C" : humidity(v)
            numbers[i].textColor = checks[i].state == .on ? ink : muted
        }
        let paired = prefs.bool(forKey: "paired")
        pairButton.title = paired ? (bridgeUnavailable ? "Enter code…" : "Unpair bridge") : "Pair bridge…"
        pairButton.attributedTitle = NSAttributedString(
            string: pairButton.title, attributes: [.font: font(14, .semibold), .foregroundColor: ink])
        logout.isEnabled = !preview
        pairButton.isEnabled = !preview
    }
    @objc func changed(_ sender: NSControl) {
        let i = sender.tag
        var flags: Int64 = 0
        for j in 0...3 where checks[j].state == .on { flags |= 1 << j }
        let lo = i & ~1
        if steps[lo].doubleValue >= steps[lo + 1].doubleValue {
            steps[i].doubleValue = Double(limits[i]) / 10
            info.stringValue = "Keep the lower limit below the upper limit."
        }
        if !preview {
            prefs.set(steps.map { tenth($0.doubleValue) }, forKey: "limits")
            prefs.set(Int(flags), forKey: "alarms")
            if flags != 0 && sender is NSButton {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
                    if !ok {
                        DispatchQueue.main.async {
                            self.info.stringValue = "Allow notifications for HemaTado in System Settings."
                        }
                    }
                }
            }
        }
        redraw()
        settingsChanged?()
    }
}
