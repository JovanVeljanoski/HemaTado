import Foundation

setbuf(stdout, nil)
do {
    if CommandLine.arguments.contains("--check-discovery") {
        do {
            _ = try Bridge.locate()
            print("Bridge ready for a code.")
        } catch { print(error.localizedDescription) }
        exit(0)
    }
    let now = Date()
    let testDomain = "org.hematado.tests." + UUID().uuidString
    let testPrefs = UserDefaults(suiteName: testDomain)!
    defer { testPrefs.removePersistentDomain(forName: testDomain) }
    for header in ["perday;r=8;t=60", "perday;t=60;r=8"] {
        Cloud.recordBudget(header, in: testPrefs, now: now)
        let budget = Cloud.budget(in: testPrefs, now: now)
        precondition(budget.left == 8 && budget.reset == 60)
        precondition(Cloud.budget(in: testPrefs, now: now.addingTimeInterval(61)).left > 12)
    }
    Cloud.recordBudget("perday;r=10", in: testPrefs, now: now.addingTimeInterval(100))
    precondition(Cloud.budget(in: testPrefs, now: now.addingTimeInterval(101)).left == 10)
    precondition(Cloud.budget(in: testPrefs, now: now.addingTimeInterval(86600)).left > 12)
    var testCalendar = Calendar(identifier: .gregorian)
    testCalendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
    let yesterday = timestamp("2026-03-28T19:00:00Z")!
    let morning = timestamp("2026-03-29T06:00:00Z")!
    precondition(
        Day.adjacent(yesterday, by: 1, today: morning, cal: testCalendar)
            == testCalendar.startOfDay(for: morning))
    precondition(Day.adjacent(morning, by: 1, today: morning, cal: testCalendar) == nil)
    print("Quota order, refill and overnight chart navigation passed")
    func delay(_ elapsed: Double, local: Bool, visible: Bool = false, alerts: Int64 = 1, left: Int = 100)
        -> Double?
    {
        Cloud.pollDelay(
            since: now.addingTimeInterval(-elapsed), local: local, visible: visible, alerts: alerts,
            budget: (left, 86400), now: now)
    }
    precondition(delay(0, local: true, alerts: 0) == nil && delay(0, local: false, alerts: 0) == nil)
    precondition(delay(30, local: true, visible: true, alerts: 0) == 30)
    precondition(delay(60, local: true, visible: true, left: 0) == 0)
    precondition(delay(300, local: true, left: 0) == 0)
    precondition(delay(100, local: false) == 1700)
    precondition(delay(0, local: false, left: 20) == 10801)
    precondition(delay(3600, local: false, left: 12) == 86401)
    precondition(Bridge.retryDelay(attempt: 0, limit: 1, visible: true, alerts: 0, immediate: false) == 3)
    precondition(Bridge.retryDelay(attempt: 1, limit: 1, visible: true, alerts: 0, immediate: false) == 60)
    precondition(Bridge.retryDelay(attempt: 8, limit: 5, visible: false, alerts: 1, immediate: false) == 300)
    precondition(Bridge.retryDelay(attempt: 8, limit: 5, visible: false, alerts: 0, immediate: true) == nil)
    precondition(Bridge.retryDelay(attempt: 8, limit: 5, visible: true, alerts: 0, immediate: true) == 0.1)
    print("Idle, local, cloud, bridge recovery, elapsed-time and reserve scheduling passed")

    var tracker = RoomAlerts()
    var low = Room(id: 1, name: "Study", air: 18, rh: 65, target: 20)
    let high = Room(id: 2, name: "Kitchen", air: 25, rh: 35, target: 19)
    var limits: [Int64] = [180, 250, 350, 650]
    func scan(_ flags: Int64 = 15) -> [Int64] {
        tracker.check([low, high], flags: flags, bounds: limits).map { $0.1 }
    }
    precondition(scan(0).isEmpty && tracker.count == 0)
    precondition(scan() == [9, 6] && tracker.count == 2)
    precondition(scan().isEmpty)
    limits[3] = 700
    precondition(scan().isEmpty && tracker.count == 2)
    low.air = nil
    precondition(scan().isEmpty && tracker.count == 2)
    low.air = 18.1
    precondition(scan().isEmpty && tracker.count == 2)
    low.air = 18.3
    precondition(scan().isEmpty && tracker.count == 1)
    low.air = 18
    precondition(scan() == [1])
    precondition(scan(1).isEmpty && tracker.count == 1)
    precondition(scan(0).isEmpty && tracker.count == 0)
    print("Alert boundaries, room count, missing sensors, hysteresis, unrelated settings and clearing passed")

    // A HomeKit poll has a check time, but no timestamp for the humidity measurement.
    let noon = calendar.startOfDay(for: now).addingTimeInterval(43200)
    var today = Day(noon)
    today.rh = [43260, 70, 43140, 52.7, 43000, 58, 43180, 101, 43190, -1]
    let raw = Room(id: 7, name: "Study", air: 19, rh: 45, target: 20, aid: 3)
    var initial = raw
    initial.recordHumidity(from: today, roomID: 8, at: noon)
    precondition(initial.humidityReport == nil)
    var past = Day(noon.addingTimeInterval(-86400))
    past.rh = [43140, 77]
    initial.recordHumidity(from: past, roomID: 7, at: noon)
    precondition(initial.humidityReport == nil)
    initial.recordHumidity(from: today, roomID: 7, at: noon)
    precondition(initial.humidityCorrection(at: noon) == nil)
    var missing = raw
    missing.rh = nil
    missing.recordHumidity(from: today, roomID: 7, at: noon)
    precondition(missing.humidityCorrection(at: noon)?.value == 52.7)
    var restored = raw
    restored.compareHumidity(with: missing, at: noon)
    precondition(restored.humidityCorrection(at: noon) == nil)
    var repeated = raw
    repeated.compareHumidity(with: initial, at: noon)
    precondition(repeated.rh == 45 && repeated.humidityCorrection(at: noon)?.value == 52.7)
    precondition(repeated.humidityCorrection(at: noon.addingTimeInterval(4440)) == nil)
    precondition(repeated.humidityCorrection(at: noon.addingTimeInterval(-120)) == nil)
    let midnight = today.start.addingTimeInterval(today.duration)
    precondition(!HumiditySample(time: midnight.addingTimeInterval(-60), value: 61).isFresh(at: midnight))
    var changed = raw
    changed.rh = 58
    changed.compareHumidity(with: repeated, at: noon)
    precondition(changed.humidityCorrection(at: noon) == nil)
    var again = changed
    again.compareHumidity(with: changed, at: noon.addingTimeInterval(30))
    again.recordHumidity(from: today, roomID: 7, at: noon.addingTimeInterval(30))
    precondition(again.humidityCorrection(at: noon.addingTimeInterval(30)) == nil)
    today.rh = [43201, 58.4]
    again.recordHumidity(from: today, roomID: 7, at: noon.addingTimeInterval(30))
    precondition(again.humidityCorrection(at: noon.addingTimeInterval(30)) == nil)
    today.rh = [43202, 61]
    again.recordHumidity(from: today, roomID: 7, at: noon.addingTimeInterval(30))
    precondition(again.humidityCorrection(at: noon.addingTimeInterval(30))?.value == 61)

    var live = Day(now)
    live.rh = [now.timeIntervalSince(live.start), 52.7]
    var mixedRoom = raw
    mixedRoom.compareHumidity(with: raw, at: now)
    mixedRoom.recordHumidity(from: live, roomID: 7, at: now)
    precondition(mixedRoom.currentHumidity == 52.7 && mixedRoom.air == 19 && mixedRoom.target == 20)
    var humidityAlerts = RoomAlerts()
    let bounds: [Int64] = [180, 250, 350, 500]
    precondition(humidityAlerts.check([mixedRoom], flags: 8, bounds: bounds).first?.1 == 8)
    var nextPoll = raw
    nextPoll.compareHumidity(with: mixedRoom, at: now)
    precondition(
        humidityAlerts.check([nextPoll], flags: 8, bounds: bounds).isEmpty && humidityAlerts.count == 1)
    nextPoll.online = false
    precondition(nextPoll.currentHumidity == 45)
    nextPoll.online = true
    nextPoll.aid = nil
    precondition(nextPoll.currentHumidity == 45)
    print("Room humidity, local recovery, report age, midnight, source changes and alerts passed")

    let config = Cloud.session.configuration
    precondition(
        config.urlCache == nil && config.httpCookieStorage == nil && config.urlCredentialStorage == nil)
    precondition(!config.httpShouldSetCookies && config.timeoutIntervalForResource == 25)
    let testURL = URL(string: "https://example.invalid/")!
    let testTask = Cloud.session.dataTask(with: testURL)
    let redirect = HTTPURLResponse(url: testURL, statusCode: 307, httpVersion: nil, headerFields: nil)!
    let decision = DispatchSemaphore(value: 0)
    (Cloud.session.delegate as? URLSessionTaskDelegate)?.urlSession?(
        Cloud.session, task: testTask,
        willPerformHTTPRedirection: redirect, newRequest: URLRequest(url: testURL)
    ) { request in
        precondition(request == nil)
        decision.signal()
    }
    precondition(decision.wait(timeout: .now() + 1) == .success)
    testTask.cancel()
    print("Cloud reserve, ephemeral session settings and redirect refusal passed")
    let charts = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fm = FileManager.default
    try fm.createDirectory(at: charts, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: charts) }
    let file = charts.appendingPathComponent("123-4-2026-03-29")
    let first = "2026-03-29T10:00:00Z"
    let second = "2026-03-29T11:00:00Z"
    let extra = "sample-private-data"
    let reading: JSON = [
        "timestamp": first, "value": ["celsius": 20.3, "unused": extra] as JSON, "sensor": extra,
    ]
    let humidity: JSON = ["timestamp": first, "value": ["percentage": 0.41, "extra": extra] as JSON]
    let measured: JSON = [
        "insideTemperature": ["dataPoints": [reading]],
        "humidity": ["percentageUnit": "UNIT_INTERVAL", "dataPoints": [humidity]] as JSON, "extra": extra,
    ]
    let heat: JSON = ["from": first, "to": second, "value": "HIGH", "extra": extra]
    let target: JSON = [
        "from": first, "to": second, "value": ["temperature": ["celsius": 21.5], "mode": extra] as JSON,
    ]
    let weatherInterval: JSON = [
        "from": first, "to": second, "value": ["temperature": ["celsius": -2.5], "state": extra] as JSON,
    ]
    let weather: JSON = [
        "condition": ["dataIntervals": [weatherInterval]],
        "slots": [
            "slots": ["04:00": ["temperature": ["celsius": 1.0]], "25:85": ["temperature": ["celsius": 1.0]]]
        ],
    ]
    let report: JSON = [
        "stripes": ["presence": "AWAY"], "weather": weather, "measuredData": measured,
        "settings": ["dataIntervals": [target]], "callForHeat": ["dataIntervals": [heat]],
    ]
    let source = try bytes(report)
    try source.write(to: file)
    let stamp = Date(timeIntervalSince1970: 1_774_782_000)
    try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
    let other = charts.appendingPathComponent("other")
    try source.write(to: other)
    let symlink = charts.appendingPathComponent("123-4-2026-03-30")
    try fm.createSymbolicLink(at: symlink, withDestinationURL: other)
    try ReportCache.migrate(in: charts)
    precondition((try? ReportCache.load(symlink, timestamp(first)!)) == nil)
    try ReportCache.migrate(in: charts)
    let untouched = try Data(contentsOf: other)
    precondition(untouched == source)
    let oldAttrs = try fm.attributesOfItem(atPath: file.path)
    precondition(oldAttrs[.modificationDate] as? Date == stamp)
    let fresh = charts.appendingPathComponent("123-4-2026-03-31")
    try ReportCache.save(Day(timestamp(first)!, report), to: fresh)
    let legacy = charts.appendingPathComponent("123-4-2026-03-28")
    let prior = try JSONDecoder().decode([[Double]].self, from: Data(contentsOf: fresh))
    try JSONEncoder().encode(Array(prior.prefix(4))).write(to: legacy)
    try ReportCache.migrate(in: charts)
    let oldDay = try ReportCache.load(legacy, timestamp(first)!)
    precondition(oldDay.legacyWeather && oldDay.air.count == 2 && oldDay.outside.isEmpty)
    for cached in [file, fresh] {
        let data = try Data(contentsOf: cached)
        let text = String(decoding: data, as: UTF8.self)
        precondition(!text.contains(extra) && !text.contains("AWAY") && !text.contains("stripes"))
        let date = timestamp(first)!
        let chart = try ReportCache.load(cached, date)
        let original = Day(date, report)
        precondition(
            chart.air == original.air && chart.rh == original.rh && chart.air.count == 2 && chart.rh.count == 2)
        precondition(
            chart.heat.count == 1 && chart.targets.count == 1 && chart.heat[0] == original.heat[0]
                && chart.targets[0] == original.targets[0])
        precondition(!chart.legacyWeather && chart.outside.count == original.outside.count)
        precondition(chart.outside.contains { $0.2 == -2.5 && $0.1 > $0.0 })
        precondition(chart.outside.allSatisfy { $0.0 >= 0 && $0.1 <= chart.duration })
        let attrs = try fm.attributesOfItem(atPath: cached.path)
        precondition(attrs[.posixPermissions] as? Int == 0o600)
    }
    print(
        "New and migrated charts preserve plotted data and timestamps, omit private fields and use private permissions"
    )
    precondition(Bridge.setupCode("012-34-567") == "012-34-567")
    precondition(Bridge.setupCode("01234567") == "012-34-567")
    precondition(Bridge.setupCode("012x34567") == nil && Bridge.setupCode("1234567") == nil)
    try Bridge.checkPairing(1)
    do {
        try Bridge.checkPairing(0)
        fatalError("Already paired")
    } catch { precondition(error.localizedDescription == Bridge.alreadyPaired) }
    let inMemory = CommandLine.arguments.dropFirst().first == "--in-memory"
    if !inMemory && CommandLine.arguments.count > 1 {
        let path = CommandLine.arguments[1] + "/"
        func data(_ s: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path + s + ".json")) }
        let rooms = try Room.decode(
            JSONSerialization.jsonObject(with: data("zones")) as! [JSON], object(data("zone.states")))
        let day = try Day(Date(), object(data("zone.dayReport")))
        precondition(rooms.first?.air == 23.27 && day.air.count >= 2 && day.rh[1] > 37 && day.rh[1] < 38)
        let report = try object(data("zone.dayReport"))
        let weather = Day(timestamp("2023-01-20T12:00:00Z")!, report)
        precondition(weather.outside.contains { $0.2 == -1.72 && $0.0 == $0.1 })
        print("Cloud fixtures including outdoor slots OK")
    }
    // Distinct thermostats in a single zone, as advertised by a V3 bridge.
    func valve(_ id: Int, _ serial: String, _ target: Double = 20, heat: Int = 0) -> JSON {
        let c: [JSON] = [
            ["type": "23", "value": "Valve"], ["type": "11", "value": 18.0 + Double(id)],
            ["type": "10", "value": 40 + id], ["type": "35", "value": target],
            ["type": "33", "value": 1], ["type": "F", "value": heat],
        ]
        let services: [JSON] = [
            ["type": "3E", "characteristics": [["type": "30", "value": serial]]],
            ["type": "4A", "characteristics": c],
        ]
        return ["aid": id, "services": services]
    }
    let multi = Room(id: 5, name: "Study", air: nil, rh: nil, target: nil, serials: ["B", "a", "c"])
    let group = [valve(2, "A"), valve(3, "B"), valve(4, "C", heat: 1)]
    let zone = Bridge.match(group, [multi]).first!
    precondition(
        zone.aid == 3 && zone.members == [3, 2, 4] && zone.air == 21 && zone.rh == 43 && zone.demand == .heating
    )
    precondition(Bridge.match(group.reversed(), [multi]).first?.aid == zone.aid)
    precondition(Bridge.match(group + [valve(5, "C")], [multi]).isEmpty)
    precondition(Bridge.match([valve(2, "A"), valve(3, "B", 21)], [multi]).isEmpty)
    var mixed = multi
    mixed.serials = ["VAa", "RUb", "VAc"]
    let trio = [valve(2, "VAA"), valve(3, "RUB"), valve(4, "VAC")]
    for order in [trio, Array(trio.reversed())] {
        let local = Bridge.match(order, [mixed]).first!
        precondition(local.aid == 2 && local.members == [2, 3, 4])
        precondition(local.air == 21 && local.rh == 43)
        let details = local.sensorDetails!
        precondition(details.contains("Using Wall thermostat") && details.contains("Radiator valve 2"))
        precondition(!details.contains("RUB") && !details.contains("VAA"))
    }
    precondition(Bridge.match([trio[0], trio[2]], [mixed]).isEmpty)
    var wireless = mixed
    wireless.serials[1] = "SUb"
    let invalidRH = Bridge.match([trio[0], valve(61, "SUB"), trio[2]], [wireless]).first!
    precondition(invalidRH.rh == nil && invalidRH.aid == 2)
    print("Room sensor selection, independent controls, safe missing data and private tooltips passed")
    var overlap = multi
    overlap.serials = ["C"]
    precondition(Bridge.match(group, [multi, overlap]).isEmpty)
    print("Grouped serials, stable selection, conflicts and duplicate rejection passed")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = PairingStore(folder: folder)
    // Virtual runners have no Secure Enclave. Only the simulator can use
    // an in-memory pairing. Local tests still exercise encrypted persistence.
    let pair: JSON
    if inMemory {
        pair = try Bridge("", simulator: true).pair("123-45-678", "sim")
        print("Simulator pairing in memory. Secure Enclave storage test skipped.")
    } else {
        let save = try store.prepare()
        let record = try Bridge("", simulator: true).pair("123-45-678", "sim")
        try save(record)
        guard let loaded = try PairingStore(folder: folder).load() else { fatalError("Missing new pairing") }
        pair = loaded
        let keyFile = folder.appendingPathComponent("bridge-v1.enc")
        let attrs = try FileManager.default.attributesOfItem(atPath: keyFile.path)
        precondition(attrs[.posixPermissions] as? Int == 0o600)
        print("Code entry, paired flag, encrypted storage and reload OK")
    }
    print("Paired")
    let b = try Bridge("", simulator: true)
    try b.verify(pair)
    print("Verified")
    let list = try b.snapshot()
    let sample = Room(id: 1, name: "Study", air: nil, rh: nil, target: nil, serials: ["default"])
    func reportedOnline(active: Bool, fault: Int) -> Bool? {
        var device = list[0]
        var services = device.list("services")
        guard
            let i = services.firstIndex(where: {
                ($0["type"] as? String)?.uppercased().hasPrefix("0000004A") == true
                    || $0["type"] as? String == "4A"
            })
        else { return nil }
        services[i]["characteristics"] =
            services[i].list("characteristics") + [
                ["type": "75", "value": active] as JSON, ["type": "77", "value": fault] as JSON,
                ["type": "00000075-ABCD-EFFF-0000-000000000000", "value": false] as JSON,
            ]
        services.append(["type": "96", "characteristics": [["type": "75", "value": false] as JSON]])
        device["services"] = services
        return Bridge.match([device], [sample]).first?.online
    }
    precondition(reportedOnline(active: true, fault: 0) == true)
    precondition(reportedOnline(active: false, fault: 0) == false)
    precondition(reportedOnline(active: true, fault: 1) == false)
    print("Thermostat status, fault and unrelated service handling passed")
    var same = list[0]
    same["aid"] = 99
    precondition(Bridge.match(list + [same], [sample]).isEmpty)
    var byName = sample
    byName.serials = []
    let named = Bridge.match(list, [byName])
    precondition(named.count == 1 && named[0].air == 20.5)
    let room = Bridge.match(list, [sample])
    guard let r = room.first else {
        exit(1)
    }
    precondition(r.air == 20.5 && r.rh == 51)
    precondition(r.demand == .heating)
    var duplicate = sample
    duplicate.id = 2
    precondition(Bridge.match(list, [sample, duplicate]).isEmpty)
    var noHumidity = list
    for i in noHumidity.indices {
        var services = noHumidity[i].list("services")
        for j in services.indices {
            services[j]["characteristics"] = services[j].list("characteristics").filter {
                let t = ($0["type"] as? String ?? "").split(separator: "-").first ?? ""
                return UInt32(t, radix: 16) != 0x10
            }
        }
        noHumidity[i]["services"] = services
    }
    let dry = Bridge.match(noHumidity, [sample])
    precondition(dry.count == 1 && dry[0].air == 20.5 && dry[0].rh == nil)
    var changedGroup = r
    changedGroup.members.append(99)
    do {
        try b.set(changedGroup, .temperature(21.5))
        fatalError("Changed membership should block writes")
    } catch is Problem {}
    let unchanged = try Bridge.match(b.snapshot(), [sample])
    precondition(unchanged.first?.target == r.target)
    print("Changed group rejected before writing passed")
    try b.set(r, .temperature(22.5))
    let updated = try Bridge.match(b.snapshot(), [sample])
    precondition(updated.first?.target == 22.5)
    try b.set(updated[0], .off)
    let off = try Bridge.match(b.snapshot(), [sample])[0]
    precondition(off.target == nil && off.demand == .off)
    try b.set(off, .on(22.5))
    let on = try Bridge.match(b.snapshot(), [sample])[0]
    precondition(on.target == 22.5 && on.demand == .heating)
    precondition(Cloud.overlay(.resume) == nil)
    let stop = Cloud.overlay(.off)!
    precondition(stop.sub("setting")["power"] as? String == "OFF" && stop.sub("setting")["temperature"] == nil)
    let start = Cloud.overlay(.on(22.5))!
    precondition(start.sub("setting").sub("temperature")["celsius"] as? Double == 22.5)
    let zones: [JSON] = [["id": 1, "type": "HEATING", "name": "Study"]]
    for (power, expected) in [(0.0, Demand.idle), (0.1, Demand.heating)] {
        let state: JSON = [
            "setting": ["power": "ON", "temperature": ["celsius": 20]] as JSON,
            "sensorDataPoints": ["insideTemperature": ["celsius": 21]],
            "activityDataPoints": ["heatingPower": ["percentage": power]],
        ]
        let parsed = Room.decode(zones, ["zoneStates": ["1": state]])[0]
        precondition(parsed.demand == expected)
    }
    print("On/off readback, local demand and cloud payloads OK")
    try b.remove(pair)
    try store.remove()
    precondition(!store.exists)
    print("Simulated local read, write, readback and unpair OK")
} catch {
    print("Error", error)
    exit(1)
}
