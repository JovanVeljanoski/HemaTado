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
    let file = folder.appendingPathComponent("bridge-v1.enc")
    let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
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
