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
    let report: JSON = [
        "stripes": ["presence": "AWAY"], "weather": extra, "measuredData": measured,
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
    let untouched = try Data(contentsOf: other)
    precondition(untouched == source)
    let oldAttrs = try fm.attributesOfItem(atPath: file.path)
    precondition(oldAttrs[.modificationDate] as? Date == stamp)
    let fresh = charts.appendingPathComponent("123-4-2026-03-31")
    try ReportCache.save(report, to: fresh)
    for cached in [file, fresh] {
        let data = try Data(contentsOf: cached)
        let text = String(decoding: data, as: UTF8.self)
        precondition(!text.contains(extra) && !text.contains("AWAY") && !text.contains("stripes"))
        let date = timestamp(first)!
        let chart = try Day(date, object(data))
        let original = Day(date, report)
        precondition(
            chart.air == original.air && chart.rh == original.rh && chart.air.count == 2 && chart.rh.count == 2)
        precondition(
            chart.heat.count == 1 && chart.targets.count == 1 && chart.heat[0] == original.heat[0]
                && chart.targets[0] == original.targets[0])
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
    if CommandLine.arguments.count > 1 {
        let path = CommandLine.arguments[1] + "/"
        func data(_ s: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path + s + ".json")) }
        let rooms = try Room.decode(
            JSONSerialization.jsonObject(with: data("zones")) as! [JSON], object(data("zone.states")))
        let day = try Day(Date(), object(data("zone.dayReport")))
        print(rooms.count, rooms.first?.air as Any, day.air.count, day.rh.prefix(2))
        precondition(rooms.first?.air == 23.27 && day.air.count >= 2 && day.rh[1] > 37 && day.rh[1] < 38)
        print("Cloud fixtures OK")
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = PairingStore(folder: folder)
    let save = try store.prepare()
    let record = try Bridge("", simulator: true).pair("123-45-678", "sim")
    try save(record)
    guard let pair = try PairingStore(folder: folder).load() else { fatalError("Missing new pairing") }
    let keyFile = folder.appendingPathComponent("bridge-v1.enc")
    let attrs = try FileManager.default.attributesOfItem(atPath: keyFile.path)
    precondition(attrs[.posixPermissions] as? Int == 0o600)
    print("Code entry, paired flag, encrypted storage and reload OK")
    print("Paired")
    let b = try Bridge("", simulator: true)
    try b.verify(pair)
    print("Verified")
    let list = try b.snapshot()
    let sample = Room(id: 1, name: "Study", air: nil, rh: nil, target: nil, serials: ["default"])
    let room = Bridge.match(list, [sample])
    guard let r = room.first else {
        print(list)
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
