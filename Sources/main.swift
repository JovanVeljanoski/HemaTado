import AppKit
import UserNotifications

let worker = DispatchQueue(label: "org.hematado.devices", qos: .userInitiated)
func onMain(_ body: @escaping () -> Void) { DispatchQueue.main.async(execute: body) }

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let window = NSWindow(
        contentRect: boxAt(0, 0, 500, 594), styleMask: [.titled, .closable, .miniaturizable],
        backing: .buffered, defer: false)
    let view = Dashboard(frame: boxAt(0, 0, 500, 594)), chart = Chart(frame: boxAt(27, 385, 446, 202))
    let settings = Settings(frame: boxAt(0, 0, 500, 519))
    lazy var sheet = NSWindow(
        contentRect: boxAt(0, 0, 500, 519), styleMask: [.titled], backing: .buffered, defer: false)
    let cloud = Cloud()
    let reports = DispatchQueue(label: "org.hematado.reports", qos: .utility)
    var current: NSTextField!, wet: NSTextField!, target: NSTextField!, status: NSTextField!,
        hint: NSTextField!, dateLabel: NSTextField!, loginStatus: NSTextField!
    var plus: NSButton!, minus: NSButton!, next: NSButton!, back: NSButton!, gear: NSButton!,
        refreshButton: NSButton!, login: NSButton!, roomButton: NSButton!, resume: NSButton!
    let power = NSSwitch()
    var switchLabel: NSTextField!, activity: NSTextField!
    var previewTarget = [Int: Double]()
    var stale = false
    private var bridgeSession: JSON?
    private var reconnecting = false
    private var bridgeMessage = ""
    private var restoreButton: NSButton!
    private var cloudConnect: NSButton!
    private var cloudNeedsLogin = false {
        didSet {
            cloudConnect?.isHidden = !cloudNeedsLogin || preview
            if resume != nil { updateResume() }
        }
    }
    var readback: Timer?
    private var localRetry: Timer?
    private var retryIndex = 0
    private var retryLimit = 0
    private var lastProbe = Date.distantPast
    // Access only on the serial device worker. A flapping bridge must not
    // turn the faster local timer into a cloud polling loop.
    private var lastCloudRead = Date.distantPast
    var rooms = [Room](), index = 0, day = Date(), pending: Double?, busy = false, writing = false
    var deferred: Timer?, poll: Timer?, lastCheck = Date.distantPast
    var lastReport = Date.distantPast
    private var deferredHistory = false
    var revision = 0
    var room: Room? { rooms.indices.contains(index) ? rooms[index] : nil }
    private var roomAlerts = RoomAlerts()
    private var requestingNotifications = false
    private var lastAttempt = Date.distantPast
    private var visible: Bool {
        window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }
    private var monitoring: Bool { visible || settings.enabled != 0 }
    var followingToday = true
    func applicationWillFinishLaunching(_ notification: Notification) {
        if !preview { UNUserNotificationCenter.current().delegate = self }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        prefs.register(defaults: ["left": 100])
        if !preview && !prefs.bool(forKey: "numericChartCache") {
            reports.async {
                do {
                    try ReportCache.migrate(in: ReportCache.directory)
                    prefs.set(true, forKey: "numericChartCache")
                } catch { /* Retry on the next launch without interrupting room readings. */  }
            }
        }
        let menu = NSMenu()
        let root = NSMenuItem()
        menu.addItem(root)
        let file = NSMenu()
        file.addItem(
            withTitle: "About HemaTado", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: "").target = NSApp
        file.addItem(.separator())
        file.addItem(withTitle: "Settings…", action: #selector(options), keyEquivalent: ",").target = self
        file.addItem(withTitle: "Refresh", action: #selector(refresh), keyEquivalent: "r").target = self
        file.addItem(
            withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(.separator())
        file.addItem(
            withTitle: "Quit HemaTado", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        root.submenu = file
        let edit = NSMenuItem()
        menu.addItem(edit)
        let e = NSMenu(title: "Edit")
        for (name, key, selector) in [
            ("Copy", "c", "copy:"), ("Paste", "v", "paste:"), ("Select All", "a", "selectAll:"),
        ] {
            e.addItem(withTitle: name, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        edit.submenu = e
        NSApp.mainMenu = menu
        window.contentView = view
        window.title = preview ? "HemaTado · Preview" : "HemaTado"
        window.backgroundColor = paper
        window.titlebarAppearsTransparent = true
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        roomButton = view.button("Rooms", nil, boxAt(23, 9, 260, 42), self, #selector(selectRoom))
        roomButton.alignment = .left
        roomButton.font = font(23, .bold)
        status = view.label("", boxAt(270, 23, 126, 21), font(12, .medium), muted, .right)
        refreshButton = view.button(
            "Refresh", "arrow.clockwise", boxAt(401, 15, 34, 32), self, #selector(refresh))
        gear = view.button("Settings", "gearshape", boxAt(442, 15, 34, 32), self, #selector(options))
        current = view.label("—", boxAt(22, 108, 258, 84), font(67, .medium), ink)
        wet = view.label("—", boxAt(312, 126, 168, 60), font(45, .medium), sea)
        target = view.label("—", boxAt(44, 238, 172, 46), font(32, .semibold))
        minus = view.button(
            "Lower by 0.5°C", "minus", boxAt(351, 228, 43, 43), self, #selector(adjust(_:)), paper)
        plus = view.button("Raise by 0.5°C", "plus", boxAt(406, 228, 43, 43), self, #selector(adjust(_:)), ink)
        plus.tag = 1
        minus.tag = -1
        activity = view.label("", boxAt(195, 88, 84, 21), font(13, .semibold))
        activity.toolTip =
            "Green means this room is calling for heat. Idle means heating is enabled but not running."
        switchLabel = view.label("", boxAt(186, 239, 58, 24), font(15, .medium), ink, .right)
        power.sizeToFit()
        power.setFrameOrigin(NSPoint(x: 254, y: 249 - power.frame.height / 2))
        power.target = self
        power.action = #selector(togglePower)
        power.setAccessibilityLabel("Room heating")
        view.addSubview(power)
        resume = view.button(
            "Resume schedule", nil, boxAt(320, 294, 153, 31), self, #selector(resumeSchedule), .white)
        resume.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        resume.imagePosition = .imageLeading
        resume.imageHugsTitle = true
        resume.layer?.cornerRadius = 11
        resume.layer?.borderWidth = 1
        hint = view.label("", boxAt(27, 300, 279, 22), font(12, .medium), muted)
        view.label("Daily climate", boxAt(27, 350, 174, 28), font(17, .semibold)).toolTip =
            "History comes from the tado° cloud report. A recent report can also update local humidity."
        back = view.button(
            "Previous day", "chevron.left", boxAt(271, 342, 34, 34), self, #selector(navigate(_:)))
        next = view.button("Next day", "chevron.right", boxAt(443, 342, 34, 34), self, #selector(navigate(_:)))
        back.tag = -1
        next.tag = 1
        dateLabel = view.label("", boxAt(303, 351, 142, 24), font(14, .medium), ink, .center)
        view.addSubview(chart)
        chart.onLegacyWeather = { [weak self] in self?.history() }
        login = view.button("Connect to tado°", nil, boxAt(135, 300, 230, 46), self, #selector(signIn), ink)
        restoreButton = view.button(
            "Enter bridge code…", nil, boxAt(121, 389, 258, 36), self, #selector(enterCode), .white)
        loginStatus = view.label("", boxAt(26, 433, 448, 56), font(13, .medium), muted, .center)
        loginStatus.maximumNumberOfLines = 2
        loginStatus.lineBreakMode = .byWordWrapping
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)

        welcome(!preview && cloud.home == 0)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if preview {
            rooms = [
                Room(id: 1, name: "Living room", air: 21.4, rh: 48, target: 21.5, manual: true, heating: true),
                Room(id: 2, name: "Bedroom", air: 18.9, rh: 56, target: 19, heating: false),
            ]
            show()
            history()
        } else if !view.welcome {
            refresh()
        }
        if preview && CommandLine.arguments.contains("--measure") {
            print("window ready ms", Int((ProcessInfo.processInfo.systemUptime - launchTime) * 1000))
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NSApp.terminate(nil) }
        }
        #if SMOKE
            if preview {
                window.performClose(nil)
                precondition(!window.isVisible && !window.isMiniaturized && !visible)
                guard let about = file.items.first, about.title == "About HemaTado", about.target === NSApp,
                    about.action == #selector(NSApplication.orderFrontStandardAboutPanel(_:))
                else { fatalError("Missing About menu item") }
                print("About HemaTado is available with the dashboard closed")
                _ = roomAlerts.check(rooms, flags: 15, bounds: [220, 250, 350, 450])
                updateBadge()
                precondition(NSApp.dockTile.badgeLabel == "2")
                clearAlerts()
                precondition(NSApp.dockTile.badgeLabel == nil)
                print("Dock badge counts affected rooms and clears")
                precondition(!applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
                precondition(window.isVisible && !window.isMiniaturized && room?.id == 1)
                print("Window closes without minimizing, Dock reopen keeps the room")
                precondition(chart.toggles.map { $0.state } == [.on, .on, .on, .off])
                for b in chart.toggles {
                    let before = b.state
                    b.performClick(nil)
                    precondition(b.state != before)
                    b.performClick(nil)
                    precondition(b.state == before)
                }
                let original = chart.day
                var example = Day(Date())
                example.air = [3600, 18.9]
                example.rh = [3600, 57]
                example.outside = [(0, 7200, -12.5)]
                example.targets = [(0, 3650, 21.5)]
                chart.day = example
                for mask in 0..<16 {
                    for b in chart.toggles {
                        let visible = (mask & (1 << b.tag)) != 0
                        if (b.state == .on) != visible { b.performClick(nil) }
                        precondition((b.state == .on) == visible)
                    }
                    chart.pointer = 3720 / example.duration
                    let rep = chart.bitmapImageRepForCachingDisplay(in: chart.bounds)!
                    chart.cacheDisplay(in: chart.bounds, to: rep)
                    if mask == 0 { continue }
                    let fields = chart.hoverText
                    let snapped = mask & 3 != 0
                    let stamp = formatted(example.start.addingTimeInterval(snapped ? 3600 : 3720), "HH:mm")
                    precondition(fields.hasPrefix("Time: " + stamp))
                    let indoor = mask & 8 == 0 ? "Temperature: 18.9°" : "Inside: 18.9°"
                    precondition(fields.contains(indoor) == (mask & 1 != 0))
                    precondition(fields.contains("Humidity: 57%") == (mask & 2 != 0))
                    precondition(fields.contains("Outside: -12.5°") == (mask & 8 != 0))
                    precondition(fields.contains("Target: 21.5°") == (mask & 4 != 0 && snapped))
                }
                chart.day = original
                chart.resetToggles()
                print("All 16 graph selections, rendering and defaults passed")
                var local = self.rooms
                local[0].aid = 1
                self.welcome(true)
                self.writing = true
                self.restoreFailed("Access denied", hasKeys: false)
                precondition(
                    !self.writing && self.view.welcome && self.loginStatus.stringValue == "Access denied")
                self.writing = true
                self.restored(local)
                precondition(
                    !self.view.welcome && self.room?.aid == 1 && !self.writing && self.restoreButton.isHidden)
                self.prepareSettings()
                self.writing = true
                self.restoreFailed("Bridge unreachable.", hasKeys: true)
                precondition(!self.writing && self.settings.info.stringValue == "Bridge unreachable.")
                self.restored(local)
                precondition(self.settings.info.stringValue.hasPrefix("Local connection verified"))
                self.cloudNeedsLogin = true
                precondition(!self.resume.isEnabled && self.plus.isEnabled && self.power.isEnabled)
                self.cloudNeedsLogin = false
                precondition(self.resume.isEnabled)
                self.chart.day?.cached = true
                self.updateDateLabel()
                self.updateDateLabel()
                precondition(self.dateLabel.stringValue == "Today · cached")
                print("Local controls during cloud re-login and cached label passed")
                self.rooms[0].sensorDetails = "Using Wall thermostat"
                self.show()
                precondition(
                    self.wet.toolTip?.contains("Wall thermostat") == true
                        && self.current.toolTip == self.wet.toolTip)
                let stamp = Date()
                var report = Day(stamp)
                report.rh = [stamp.timeIntervalSince(report.start), 53.1]
                self.rooms[0].recordHumidity(from: report, roomID: local[0].id, at: stamp)
                self.displayRooms(local)
                precondition(self.wet.stringValue == "53%" && self.view.humiditySource.hasPrefix("Cloud"))
                precondition(
                    self.current.stringValue == "21.4°" && self.wet.toolTip?.contains("report") == true)
                local[0].rh = 51
                self.displayRooms(local)
                precondition(self.wet.stringValue == "51%" && self.view.humiditySource.isEmpty)
                print("Corrected humidity label, temperature and local recovery passed")
                self.rooms[0].aid = nil
                self.rooms[0].sensorDetails = nil
                self.show()
                precondition(self.wet.toolTip == nil && self.current.toolTip == nil)
                print("Pairing success and failure on welcome and settings passed")
                precondition(!self.plus.isHidden && self.plus.isEnabled)
                precondition(self.view.lit && self.power.state == .on)
                self.power.state = .off
                self.togglePower()
                precondition(self.room?.target == nil && !self.view.lit && self.resume.isEnabled)
                self.plus.performClick(nil)
                precondition(
                    self.room?.target == nil && self.nextTarget(self.rooms[0]) == 22 && self.pending == nil)
                self.resume.performClick(nil)
                precondition(self.room?.target == 20 && !self.resume.isEnabled)
                self.rooms[0].target = 21.5
                self.show()
                self.power.state = .off
                self.togglePower()
                self.power.state = .on
                self.togglePower()
                precondition(self.room?.target == 21.5 && self.activity.stringValue == "Idle")
                print("Heating indicator, off, resume and on passed")
                self.plus.performClick(nil)
                self.plus.performClick(nil)
                precondition(self.pending == 22.5)
                NSApp.terminate(nil)
            }
        #endif
        if preview && CommandLine.arguments.contains("--render") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                self.capture(self.view, "window")
                self.chart.pointer = 0.32
                self.capture(self.view, "hover")
                self.chart.toggles[3].performClick(nil)
                self.chart.day?.targets = [(0, 86400, 21.5)]
                self.chart.pointer = 0.32
                self.capture(self.view, "outside")
                self.chart.toggles[3].performClick(nil)
                self.power.state = .off
                self.togglePower()
                self.capture(self.view, "off")
                self.power.state = .on
                self.togglePower()
                self.capture(self.view, "idle")
                self.welcome(true)
                self.capture(self.view, "welcome")
                self.prepareSettings()
                self.capture(self.settings, "settings")
                NSApp.terminate(nil)
            }
        }
    }
    func capture(_ v: NSView, _ name: String) {
        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: "build/" + name + ".png"))
    }
    func welcome(_ value: Bool) {
        view.welcome = value
        for v in view.subviews { v.isHidden = value }
        login.isHidden = !value
        loginStatus.isHidden = !value
        restoreButton.isHidden =
            !value || (prefs.array(forKey: "rooms") ?? []).isEmpty || preview || PairingStore.current.exists
        restoreButton.isEnabled = !busy
        if value {
            poll?.invalidate()
            readback?.invalidate()
        }
        if !value { show() }
    }
    @objc func signIn() {
        guard !busy, !preview, !writing else { return }
        cancelRetries()
        login.isEnabled = false
        restoreButton.isEnabled = false
        busy = true
        loginStatus.stringValue = "Opening tado°…"
        worker.async { [self] in
            do {
                try cloud.login { code in self.loginStatus.stringValue = "Approve code \(code) in your browser."
                }
                onMain {
                    self.busy = false
                    self.login.isEnabled = true
                    self.restoreButton.isEnabled = true
                    self.cloudNeedsLogin = false
                    self.welcome(false)
                    self.refresh()
                    NSApp.activate(ignoringOtherApps: true)
                }
            } catch {
                onMain {
                    self.loginStatus.stringValue = error.localizedDescription
                    self.login.isEnabled = true
                    self.restoreButton.isEnabled = true
                    self.busy = false
                }
            }
        }
    }
    @objc func selectRoom() {
        guard !writing, pending == nil else { return }
        let menu = NSMenu()
        for (i, r) in rooms.enumerated() {
            let item = menu.addItem(
                withTitle: r.name + "     " + temp(r.air) + "   " + humidity(r.currentHumidity),
                action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.state = i == index ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 25, y: 51), in: view)
    }
    @objc func choose(_ item: NSMenuItem) {
        guard rooms.indices.contains(item.tag) else { return }
        index = item.tag
        if !preview { prefs.set(rooms[index].id, forKey: "selected") }
        show()
        history()
    }
    func nextTarget(_ room: Room) -> Double {
        preview ? previewTarget[room.id] ?? 20 : room.restore
    }
    private func updateResume() {
        // HAP exposes mode but does not tell us whether a schedule override exists.
        resume.isEnabled =
            !cloudNeedsLogin && room?.online == true && !stale && !busy && !writing && pending == nil
            && (room?.aid != nil || room?.manual == true)
        resume.toolTip =
            cloudNeedsLogin
            ? "Connect to tado° in Settings to resume the schedule."
            : "Clear the manual setting and follow this room’s tado° schedule."
        resume.layer?.backgroundColor = (resume.isEnabled ? sea : rule).cgColor
        resume.layer?.borderColor = (resume.isEnabled ? sea : color(0xdcdad4)).cgColor
        resume.contentTintColor = resume.isEnabled ? .white : muted
        resume.attributedTitle = NSAttributedString(
            string: "Resume schedule",
            attributes: [
                .font: font(13, .semibold),
                .foregroundColor: resume.isEnabled ? NSColor.white : muted,
            ])
    }
    func show() {
        guard !view.welcome else { return }
        let r = room
        let enabled = (r?.online == true && !busy && !writing && !stale)
        minus.isEnabled = enabled
        plus.isEnabled = enabled
        let isOn = r?.target != nil
        let live = r != nil && !stale
        if !writing { power.state = isOn ? .on : .off }
        power.isEnabled = live && enabled && pending == nil
        power.toolTip =
            isOn
            ? "Turn off this room"
            : "Turn on at " + temp(r.map(nextTarget)) + "C"
        switchLabel.stringValue = r == nil ? "" : isOn ? "On" : "Off"
        let demand: Demand = live ? (r?.demand ?? .unknown) : .unknown
        view.lit = demand == .heating
        activity.stringValue = r == nil ? "—" : demand.rawValue
        activity.textColor = view.lit ? color(0x107448) : muted
        updateResume()
        refreshButton.isEnabled = !busy && !writing && pending == nil
        roomButton.title = (r?.name ?? "Rooms") + (rooms.count > 1 ? "  ⌄" : "")
        current.stringValue = temp(r?.air)
        let correction = r?.humidityCorrection(at: Date())
        wet.stringValue = humidity(correction?.value ?? r?.rh)
        let reportTime = correction.map { formatted($0.time, "HH:mm") }
        view.humiditySource = reportTime.map { "Cloud · " + $0 } ?? ""
        let details = r?.sensorDetails.map {
            $0 + "\nLast bridge check " + formatted(lastCheck, "HH:mm:ss") + ". Sensor sample time unavailable."
        }
        if let reportTime {
            wet.toolTip =
                "Humidity from today’s tado° report at " + reportTime
                + ".\nBridge readings below.\n" + (details ?? "")
        } else {
            wet.toolTip = details
        }
        current.toolTip = details
        view.standby = !isOn && r != nil
        target.stringValue = temp(pending ?? r?.target ?? r.map(nextTarget))
        target.textColor = view.standby ? muted : ink
        status.stringValue =
            busy
            ? "Updating…"
            : (preview
                ? "Preview"
                : (r == nil
                    ? ""
                    : (stale ? "Stale" : r?.aid != nil ? "Local" : "Cloud") + " · "
                        + formatted(lastCheck, "HH:mm")))
        hint.toolTip = nil
        hint.stringValue =
            writing
            ? "Saving…"
            : (r?.online == false
                ? "Room offline"
                : (r?.aid != nil
                    ? "Uses the bridge’s manual duration."
                    : (r?.manual == true ? "Manual control" : "Following schedule")))
        if r?.target == nil, let r, r.online, !writing {
            hint.stringValue = "Adjust the target, then switch on."
        }
        if r == nil { hint.stringValue = busy ? "Getting your rooms…" : "Refresh to connect." }
        if r != nil && r?.aid == nil && !Cloud.automaticAllowed && !busy && !writing {
            hint.stringValue =
                "Low cloud quota · " + String(prefs.integer(forKey: "left"))
                + " left. Refresh with ⌘R."
        }
        updateDateLabel()
        next.isEnabled = !calendar.isDateInToday(day) && day < Date()
        back.isEnabled = r != nil
    }
    private func updateDateLabel() {
        let today = calendar.isDateInToday(day)
        let cached = chart.day?.cached == true && chart.day?.start == calendar.startOfDay(for: day)
        dateLabel.stringValue =
            (today ? "Today" : formatted(day, cached ? "d MMM" : "d MMM yyyy")) + (cached ? " · cached" : "")
        dateLabel.toolTip =
            cached && chart.day?.needsLogin == true ? "Connect to tado° in Settings to refresh the chart." : nil
    }
    func link(checking: Bool = false) throws -> Bridge {
        if bridgeSession == nil { bridgeSession = try PairingStore.current.load() }
        return try Self.verified(bridgeSession, checking: checking)
    }
    private static func verified(_ keys: JSON?, checking: Bool) throws -> Bridge {
        guard let j = keys, let name = j["service"] as? String
        else {
            throw Problem("Pair the bridge first.")
        }
        let b = try Bridge(name, connectTimeout: checking ? 5 : 1.5)
        do { try b.verify(j) } catch {
            throw Problem("The bridge could not verify this pairing. Check your home network.")
        }
        return b
    }
    private struct Incomplete: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
        init(_ text: String) { detail = text }
    }
    func localRooms(checking: Bool = false) throws -> [Room] {
        try Self.readRooms(link(checking: checking))
    }
    private static func readRooms(_ b: Bridge) throws -> [Room] {
        guard let zones = prefs.array(forKey: "rooms") as? [JSON], !zones.isEmpty else {
            throw Problem("Sign in to tado° once to load your rooms.")
        }
        let list: [JSON]
        do { list = try b.snapshot() } catch {
            throw Incomplete("Connected, but the bridge did not return room data. Retry on home Wi-Fi.")
        }
        let local = Bridge.match(list, Room.decode(zones, [:]))
        guard local.count == zones.count else {
            throw Incomplete(
                "Bridge answered. Matched " + String(local.count) + " of " + String(zones.count)
                    + " rooms. Check the room names and devices.")
        }
        guard local.contains(where: { $0.online }) else {
            throw Incomplete("Bridge answered, but all rooms are offline.")
        }
        return local
    }
    func bridgeStatus(_ message: String) {
        bridgeMessage = message
        if let info = settings.info { info.stringValue = message }
        if view.welcome { loginStatus.stringValue = message }
    }
    func fetch(explicit: Bool) throws -> [Room] {
        if prefs.bool(forKey: "paired") {
            do {
                let found = try localRooms()
                onMain {
                    self.bridgeStatus("Local connection verified. Room readings are coming from your bridge.")
                }
                return found
            } catch {
                let reason = error.localizedDescription
                let limit = error is Incomplete ? 5 : 1
                onMain {
                    self.bridgeStatus(reason)
                    self.lastProbe = Date()
                    self.retryLimit = limit
                }
            }
        }
        // The bridge may be out of range after wake or leaving home.
        // Automatic fallback must still respect the cloud reserve.
        guard explicit || Cloud.automaticAllowed else {
            throw Problem("Low cloud quota. Refresh manually with ⌘R.")
        }
        if !explicit && prefs.bool(forKey: "paired"),
            let delay = Cloud.pollDelay(
                since: lastCloudRead, local: false, visible: true,
                alerts: 0, budget: Cloud.budget()), delay > 0
        {
            throw Problem("Bridge unavailable. Retrying locally. Use ⌘R for Cloud.")
        }
        lastCloudRead = Date()
        return try cloud.rooms()
    }
    // A reachable bridge can briefly return incomplete readings. Retry only
    // the local read, independently of the much slower cloud quota timer.
    private func cancelRetries() {
        localRetry?.invalidate()
        localRetry = nil
        retryToken = nil
        retryIndex = 0
        retryLimit = 0
    }
    private func retryBridge(onReturn: Bool = false) {
        guard !preview, !quitting, retryLimit > 0, retryToken == nil, !busy, !writing,
            prefs.bool(forKey: "paired"), monitoring, PairingStore.current.exists
        else { return }
        let now = Date()
        let immediate = onReturn && now.timeIntervalSince(lastProbe) >= 15
        if immediate {
            localRetry?.invalidate()
        } else if localRetry?.isValid == true {
            return
        }
        guard
            let delay = Bridge.retryDelay(
                attempt: retryIndex, limit: retryLimit, visible: visible, alerts: settings.enabled,
                immediate: immediate)
        else { return }
        localRetry = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) {
            [weak self] _ in
            guard let self, !self.quitting, prefs.bool(forKey: "paired"),
                self.monitoring
            else { return }
            self.localRetry = nil
            guard !self.busy, !self.writing, self.pending == nil else {
                self.retryBridge()
                return
            }
            self.lastProbe = Date()
            self.retryIndex += 1
            let attempt = self.retryIndex
            self.workerRetry(attempt)
        }
    }
    private func workerRetry(_ attempt: Int) {
        // Keep cloud controls responsive during discovery. Discard a result
        // superseded by a command, sign-in or a newer refresh.
        let token = UUID()
        retryToken = token
        // Retry reads have their own connection and immutable pairing data.
        // Never access the device worker's mutable bridgeSession on this queue.
        DispatchQueue.global(qos: .utility).async { [self] in
            let result = Result {
                try Self.readRooms(Self.verified(PairingStore.current.load(), checking: false))
            }
            onMain {
                guard self.retryToken == token, self.retryIndex == attempt, !self.quitting else { return }
                self.retryToken = nil
                if self.busy || self.writing || self.pending != nil {
                    self.retryBridge()
                    return
                }
                switch result {
                case .success(let found):
                    if self.view.welcome { self.welcome(false) }
                    self.bridgeStatus("Local connection verified. Room readings are coming from your bridge.")
                    self.displayRooms(found)
                    if self.visible && self.chart.day == nil && self.lastReport == .distantPast {
                        self.history(false)
                    }
                case .failure(let error):
                    if error is Incomplete { self.retryLimit = 5 }
                    self.bridgeStatus(error.localizedDescription)
                    self.retryBridge()
                }
            }
        }
    }
    private var retryToken: UUID?
    private func displayRooms(_ result: [Room]) {
        if result.first?.aid != nil { cancelRetries() }
        let chosen = room?.id ?? prefs.integer(forKey: "selected")
        index = result.firstIndex(where: { $0.id == chosen }) ?? 0
        lastCheck = Date()
        rooms = result.map { reading in
            var next = reading
            next.compareHumidity(with: rooms.first { $0.id == reading.id }, at: lastCheck)
            return next
        }
        stale = false
        busy = false
        lastAttempt = lastCheck
        alerts()
        show()
        schedule()
    }
    @objc func refresh() { update(true) }
    @objc func automatic() {
        guard monitoring, !quitting else { return }
        if busy || writing || pending != nil {
            schedule(minimum: 5)
            return
        }
        update(false)
    }
    func update(_ explicit: Bool, readbackOnly: Bool = false) {
        guard !preview, !view.welcome, !busy, !writing, pending == nil else { return }
        cancelRetries()
        if followingToday { day = Date() }
        if !explicit && !prefs.bool(forKey: "paired") && !Cloud.automaticAllowed {
            schedule()
            return
        }
        poll?.invalidate()
        busy = true
        show()
        worker.async { [self] in
            do {
                let result = try fetch(explicit: explicit)
                onMain {
                    self.displayRooms(result)
                    if !readbackOnly && self.visible
                        && (self.deferredHistory || self.chart.day == nil || calendar.isDateInToday(self.day))
                    {
                        if explicit || self.reportDue {
                            self.history(explicit)
                        }
                    }
                }
            } catch {
                onMain {
                    self.busy = false
                    self.lastAttempt = Date()
                    self.stale = true
                    self.show()
                    self.hint.stringValue = error.localizedDescription
                    self.hint.toolTip = error.localizedDescription
                    self.schedule()
                    if error.localizedDescription.hasPrefix("Sign in") && (explicit || self.rooms.isEmpty) {
                        self.welcome(true)
                        self.cloudNeedsLogin = true
                        self.loginStatus.stringValue =
                            !self.restoreButton.isHidden
                            ? "Use the code on an unpaired bridge or reconnect to tado°."
                            : "Reconnect in your browser to restore room readings."
                    }
                }
            }
        }
    }
    @objc func adjust(_ sender: NSButton) {
        guard let r = room, r.online, !writing, !busy else { return }
        let value = ht_adjust(
            tenth(pending ?? r.target ?? nextTarget(r)), tenth(r.air), Int64(sender.tag), tenth(r.minT),
            tenth(r.maxT))
        guard value >= 50 && value <= 250 else { return }
        if r.target == nil {
            if preview {
                previewTarget[r.id] = Double(value) / 10
            } else {
                prefs.set(Double(value) / 10, forKey: r.restoreKey)
            }
            show()
            return
        }
        pending = Double(value) / 10
        deferred?.invalidate()
        deferred = Timer.scheduledTimer(withTimeInterval: 0.48, repeats: false) { [weak self] _ in
            self?.commit()
        }
        show()
    }
    @objc func togglePower() {
        guard let r = room, power.isEnabled else {
            show()
            return
        }
        let restore = nextTarget(r)
        perform(power.state == .on ? .on(restore) : .off)
    }
    @objc func resumeSchedule() {
        guard resume.isEnabled else { return }
        perform(.resume)
    }
    func commit() {
        guard let value = pending else {
            finishQuit()
            return
        }
        pending = nil
        perform(.temperature(value))
    }
    func perform(_ command: Control) {
        guard let r = room, !writing, !busy, !stale else {
            show()
            finishQuit()
            return
        }
        deferred?.invalidate()
        let route = ht_route(
            r.aid == nil ? 0 : 1, r.online ? 1 : 0, tenth(r.target), command.requested, tenth(r.minT),
            tenth(r.maxT))
        if route == 0 {
            show()
            finishQuit()
            return
        }
        if preview {
            if case .off = command { previewTarget[r.id] = r.target }
            if case .resume = command {
                rooms[index].target = 20
                rooms[index].manual = false
            } else {
                rooms[index].target = command.target
                rooms[index].manual = true
            }
            rooms[index].heating = false
            show()
            #if SMOKE
                if quitting {
                    precondition(command.target == 22.5)
                    print("Quick quit committed final value", command.target!)
                }
            #endif
            finishQuit()
            return
        }
        cancelRetries()
        readback?.invalidate()
        writing = true
        show()
        worker.async { [self] in
            do {
                if route == 1 { try link().set(r, command) } else { try cloud.change(r, command) }
                onMain {
                    self.writing = false
                    if case .off = command, let old = r.target { prefs.set(old, forKey: r.restoreKey) }
                    if case .resume = command {
                        self.rooms[self.index].manual = false
                    } else {
                        self.rooms[self.index].target = command.target
                        self.rooms[self.index].manual = true
                    }
                    // A successful write acknowledges the target, not actual heat demand.
                    self.rooms[self.index].heating = nil
                    self.show()
                    if !self.quitting {
                        self.readback = Timer.scheduledTimer(
                            withTimeInterval: route == 1 ? 1.2 : 1.8, repeats: false
                        ) { [weak self] _ in
                            self?.update(true, readbackOnly: true)
                        }
                    }
                    self.finishQuit()
                }
            } catch {
                onMain {
                    self.writing = false
                    let signIn = error.localizedDescription.hasPrefix("Sign in")
                    if signIn { self.cloudNeedsLogin = true }
                    self.stale = !signIn || r.aid == nil
                    self.show()
                    self.hint.stringValue =
                        signIn ? "Connect to tado° in Settings." : "Change unconfirmed. Refresh to check."
                    self.hint.toolTip = error.localizedDescription
                    self.finishQuit(error.localizedDescription)
                }
            }
        }
    }
    var quitting = false
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if preview && pending == nil { return .terminateNow }
        if writing || pending != nil {
            quitting = true
            if !writing {
                deferred?.invalidate()
                DispatchQueue.main.async { self.commit() }
            }
            return .terminateLater
        }
        return .terminateNow
    }
    func finishQuit(_ error: String? = nil) {
        if quitting {
            quitting = false
            if error != nil { window.makeKeyAndOrderFront(nil) }
            NSApp.reply(toApplicationShouldTerminate: error == nil)
        }
    }
    // AppKit closes the window normally. Keep the dashboard and the Dock app alive.
    private func reveal() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reveal()
        return false
    }
    @objc func navigate(_ sender: NSButton) {
        if let d = Day.adjacent(day, by: sender.tag) {
            day = d
            followingToday = calendar.isDateInToday(d)
            show()
            history()
        }
    }
    func history(_ explicit: Bool = true) {
        guard let r = room else { return }
        revision += 1
        let ticket = revision
        let outside = chart.outsideEnabled
        let date = day
        if preview {
            var sample = Day(day)
            for i in 0...93 {
                let x = Double(i)
                sample.air += [x * 900, 20.2 - 0.8 * sin(x / 8) + 0.15 * cos(x / 3) + x / 105]
                sample.rh += [x * 900, 49.5 + 3 * cos(x / 9) + 0.9 * sin(x / 3)]
            }
            for i in 0..<47 {
                sample.outside.append(
                    (Double(i) * 1800, Double(i + 1) * 1800, 9.5 - 3.2 * cos(Double(i - 6) / 7.5)))
            }
            sample.heat = [(20300, 25200, 0.66), (27300, 35100, 1), (66800, 72100, 0.66)]
            chart.day = sample
            return
        }
        if chart.day?.start != calendar.startOfDay(for: day) || chart.identifier?.rawValue != String(r.id) {
            chart.day = nil
        }
        chart.identifier = NSUserInterfaceItemIdentifier(String(r.id))
        updateDateLabel()
        chart.message = "Loading…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [self] in
            guard ticket == revision else { return }
            guard visible else {
                deferredHistory = true
                return
            }
            deferredHistory = false
            reports.async {
                do {
                    guard
                        DispatchQueue.main.sync(execute: {
                            guard self.revision == ticket else { return false }
                            self.deferredHistory = !self.visible
                            return !self.deferredHistory
                        })
                    else {
                        return
                    }
                    let d = try self.cloud.report(r.id, date, explicit: explicit, outside: outside)
                    onMain {
                        if ticket == self.revision {
                            self.chart.message = "No readings for this day."
                            self.chart.day = d
                            self.lastReport = Date()
                            if d.needsLogin { self.cloudNeedsLogin = true }
                            if self.room?.id == r.id, self.room?.aid != nil, !self.stale,
                                calendar.isDateInToday(d.start)
                            {
                                self.rooms[self.index].recordHumidity(
                                    from: d, roomID: r.id, at: self.lastReport)
                                self.alerts()
                                self.show()
                            } else {
                                self.updateDateLabel()
                            }
                        }
                    }
                } catch {
                    onMain {
                        if ticket == self.revision {
                            self.lastReport = Date()
                            if error.localizedDescription.hasPrefix("Sign in") {
                                self.cloudNeedsLogin = true
                                self.chart.message = "For daily history, connect to tado° in Settings."
                            } else {
                                self.chart.message = error.localizedDescription
                            }
                        }
                    }
                }
            }
        }
    }
    func prepareSettings() {
        guard settings.checks.isEmpty else { return }
        sheet.contentView = settings
        sheet.title = "Settings"
        sheet.isReleasedWhenClosed = false
        settings.setup(self)
        cloudConnect = settings.button(
            "Connect to tado°", nil, boxAt(186, 342, 159, 36), self, #selector(reconnectCloud), .white)
        cloudConnect.isHidden = true
        settings.settingsChanged = { [weak self] enabled in
            guard let self, !preview else { return }
            if self.settings.enabled == 0 { self.clearAlerts() }
            self.schedule()
            if enabled { self.requestNotifications() }
        }
    }
    @objc func reconnectCloud() {
        guard !busy, !writing else { return }
        window.endSheet(sheet)
        welcome(true)
        signIn()
    }
    @objc func options() {
        guard !view.welcome, window.attachedSheet == nil, !writing, pending == nil else { return }
        prepareSettings()
        reconnecting = prefs.bool(forKey: "paired") && !PairingStore.current.exists
        settings.bridgeUnavailable = reconnecting
        settings.redraw()
        cloudConnect.isHidden = !cloudNeedsLogin || preview
        settings.info.stringValue =
            prefs.bool(forKey: "paired")
            ? (bridgeMessage.isEmpty ? "Checking saved pairing…" : bridgeMessage)
            : "Pairing uses the HomeKit code printed on your bridge."
        window.beginSheet(sheet) { [weak self] _ in
            self?.schedule()
            self?.alerts()
        }
        if !preview && prefs.bool(forKey: "paired") {
            settings.pairButton.isEnabled = false
            worker.async { [self] in
                let available = bridgeSession != nil || (try? PairingStore.current.load()) != nil
                onMain {
                    self.reconnecting = !available
                    self.settings.bridgeUnavailable = !available
                    self.settings.redraw()
                    if !available {
                        self.settings.info.stringValue =
                            "Use the sticker code. If the bridge is still paired, unpair it in the original app first."
                    }
                }
            }
        }
    }
    @objc func done() { window.endSheet(sheet) }
    @objc func enterCode() {
        guard !preview, !writing, !busy else { return }
        cancelRetries()
        let alert = NSAlert()
        alert.messageText = "Enter bridge code"
        alert.informativeText =
            "Use the 8-digit HomeKit code printed on your tado° Internet Bridge. If it’s already paired, unpair it in the original app first."
        let field = NSSecureTextField(frame: boxAt(0, 0, 220, 25))
        field.placeholderString = "XXX-XX-XXX"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Pair")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let pin = Bridge.setupCode(field.stringValue)
        field.stringValue = ""
        guard let pin else {
            bridgeStatus("Enter all eight digits of the bridge code.")
            return
        }
        writing = true
        settings.pairButton?.isEnabled = false
        settings.logout?.isEnabled = false
        restoreButton.isEnabled = false
        login.isEnabled = false
        bridgeStatus("Looking for your bridge…")
        worker.async { [self] in
            do {
                let name = try Bridge.locate()
                let save = try PairingStore.current.prepare()
                onMain { self.bridgeStatus("Pairing with your bridge…") }
                let keys = try Bridge(name).pair(pin, name)
                do { try save(keys) } catch {
                    // Undo only the pairing just made if persistence failed.
                    let rollback = try Bridge(name)
                    try rollback.verify(keys)
                    try rollback.remove(keys)
                    throw error
                }
                bridgeSession = keys
                prefs.set(true, forKey: "paired")
                onMain { self.bridgeStatus("Paired. Reading rooms…") }
                let found = try localRooms(checking: true)
                onMain { self.restored(found) }
            } catch {
                let hasKeys = bridgeSession != nil
                onMain { self.restoreFailed(error.localizedDescription, hasKeys: hasKeys) }
            }
        }
    }
    private func restored(_ found: [Room]) {
        completeRestore(available: true)
        if view.welcome { welcome(false) }
        displayRooms(found)
        bridgeStatus("Local connection verified. Your bridge returned live room readings.")
        history()
        finishQuit()
    }
    private func restoreFailed(_ reason: String, hasKeys: Bool) {
        completeRestore(available: hasKeys)
        bridgeStatus(reason)
        schedule()
        finishQuit(reason)
    }
    private func completeRestore(available: Bool) {
        writing = false
        reconnecting = !available
        settings.bridgeUnavailable = !available
        login.isEnabled = true
        restoreButton.isEnabled = true
        if !settings.checks.isEmpty { settings.redraw() }
    }
    @objc func pair() {
        guard !preview, !writing, !busy else { return }
        guard prefs.bool(forKey: "paired"), !reconnecting else {
            enterCode()
            return
        }
        cancelRetries()
        let alert = NSAlert()
        alert.messageText = "Unpair the local bridge?"
        alert.informativeText = "Local control will stop. You can still use the cloud."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Unpair")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        bridgeStatus("Contacting the bridge…")
        settings.pairButton.isEnabled = false
        writing = true
        worker.async { [self] in
            do {
                guard let info = try bridgeSession ?? PairingStore.current.load() else {
                    throw Problem("Missing pairing record.")
                }
                try link().remove(info)
                bridgeSession = nil
                prefs.set(false, forKey: "paired")
                try PairingStore.current.remove()
                onMain {
                    self.completeRestore(available: false)
                    self.bridgeStatus("Bridge unpaired.")
                    self.refresh()
                    self.finishQuit()
                }
            } catch {
                let hasKeys = bridgeSession != nil
                onMain { self.restoreFailed(error.localizedDescription, hasKeys: hasKeys) }
            }
        }
    }
    @objc func signOut() {
        guard !preview, !busy, !writing else {
            settings.info.stringValue = "Finish updating first."
            return
        }
        let paired = prefs.bool(forKey: "paired")
        if paired {
            let alert = NSAlert()
            alert.messageText = "Sign out and forget the bridge on this Mac?"
            alert.informativeText =
                "This deletes your local bridge key. The bridge will remain paired and may require a HomeKit reset to use again. If you’re at home, cancel and use Unpair bridge first."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Forget and Sign Out").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        cancelRetries()
        poll?.invalidate()
        revision += 1
        busy = true
        show()
        window.endSheet(sheet)
        worker.async {
            do {
                self.reports.sync {}
                try Vault.save("cloud", nil)
                let dir = ReportCache.directory
                if FileManager.default.fileExists(atPath: dir.path) {
                    try FileManager.default.removeItem(at: dir)
                }
                if paired {
                    try PairingStore.current.remove()
                    self.bridgeSession = nil
                }
                prefs.removePersistentDomain(forName: "org.hematado.mac")
                onMain {
                    self.busy = false
                    self.rooms = []
                    self.reconnecting = false
                    self.cloudNeedsLogin = false
                    self.bridgeMessage = ""
                    self.lastReport = .distantPast
                    self.deferredHistory = false
                    UNUserNotificationCenter.current().removeAllDeliveredNotifications()
                    UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
                    self.clearAlerts()
                    self.lastAttempt = .distantPast
                    self.settings.reset()
                    self.followingToday = true
                    self.day = Date()
                    self.chart.day = nil
                    self.chart.resetToggles()
                    self.loginStatus.stringValue = ""
                    self.welcome(true)
                }
            } catch {
                onMain {
                    self.busy = false
                    self.show()
                    self.schedule()
                    self.hint.stringValue = error.localizedDescription
                }
            }
        }
    }
    // Keep an absolute deadline so focus changes cannot postpone an alert.
    func schedule(minimum: TimeInterval = 0.1) {
        poll?.invalidate()
        if !monitoring {
            localRetry?.invalidate()
            localRetry = nil
            return
        }
        retryBridge()
        guard !preview, !view.welcome, !quitting else { return }
        let delay = Cloud.pollDelay(
            since: lastAttempt, local: room?.aid != nil && !stale,
            visible: visible, alerts: settings.enabled, budget: Cloud.budget())
        guard let delay else { return }
        poll = Timer.scheduledTimer(
            timeInterval: max(minimum, delay), target: self,
            selector: #selector(automatic), userInfo: nil, repeats: false)
        poll?.tolerance = min(10, delay * 0.05)
    }
    private var reportDue: Bool {
        deferredHistory || Date().timeIntervalSince(lastReport) >= 3600
            || (followingToday && chart.day.map { !calendar.isDateInToday($0.start) } == true)
    }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard gear != nil else { return }
        schedule()
        if visible { checkOnReturn() }
        if visible && !preview && !view.welcome && !writing
            && (deferredHistory || (followingToday && reportDue))
        {
            if followingToday { day = Date() }
            history(false)
        }
    }
    @objc func wake() {
        if followingToday { day = Date() }
        schedule()
        checkOnReturn()
    }
    private func checkOnReturn() {
        guard monitoring, !quitting, !busy, !writing, pending == nil, readback?.isValid != true else { return }
        if retryLimit > 0 {
            retryBridge(onReturn: true)
        } else if room?.aid != nil, Date().timeIntervalSince(lastAttempt) >= 15 {
            update(false)
        }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        if gear != nil {
            schedule()
            checkOnReturn()
        }
    }

    private func requestNotifications() {
        guard !requestingNotifications else { return }
        requestingNotifications = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            onMain {
                self.requestingNotifications = false
                if !ok && self.settings.enabled != 0 {
                    self.settings.info.stringValue =
                        "Allow HemaTado notifications in System Settings for banners and sound."
                }
                if self.window.attachedSheet == nil { self.alerts() }
            }
        }
    }
    private func clearAlerts() {
        roomAlerts = RoomAlerts()
        NSApp.dockTile.badgeLabel = nil
    }
    private func updateBadge() {
        let badge = roomAlerts.count == 0 ? nil : String(roomAlerts.count)
        if NSApp.dockTile.badgeLabel != badge { NSApp.dockTile.badgeLabel = badge }
    }
    private func alerts() {
        guard !preview else { return }
        let flags = settings.enabled
        if flags == 0 {
            if roomAlerts.count > 0 { clearAlerts() }
            return
        }
        // Do not latch a crossing before macOS resolves the permission request.
        guard !requestingNotifications, !view.welcome, !busy else { return }
        let bounds = settings.limits
        let events = roomAlerts.check(rooms, flags: flags, bounds: bounds, stale: stale)
        updateBadge()
        for (r, fresh) in events {
            let content = UNMutableNotificationContent()
            content.title = r.name
            content.body = (0...3).filter { fresh & (1 << $0) != 0 }.map { i in
                let v = Double(bounds[i]) / 10
                return settings.labels[i] + " " + (i < 2 ? temp(v) + "C" : humidity(v)) + " · "
                    + (i < 2 ? temp(r.air) : humidity(r.currentHumidity))
            }.joined(separator: "\n")
            content.sound = .default
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "room-\(r.id)", content: content, trigger: nil))
        }
    }
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        onMain {
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier { self.reveal() }
            completionHandler()
        }
    }
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) { completionHandler([.banner, .sound]) }
}
let launchTime = ProcessInfo.processInfo.systemUptime
let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.appearance = NSAppearance(named: .aqua)
let delegate = App()
app.delegate = delegate
app.run()
