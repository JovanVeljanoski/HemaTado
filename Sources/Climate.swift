import Foundation
import Security

typealias JSON = [String: Any]
struct Problem: LocalizedError {
    var message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}
func object(_ data: Data) throws -> JSON {
    guard let j = try JSONSerialization.jsonObject(with: data) as? JSON else {
        throw Problem("Unexpected response.")
    }
    return j
}
func bytes(_ j: JSON) throws -> Data { try JSONSerialization.data(withJSONObject: j) }
func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
extension Dictionary where Key == String, Value == Any {
    func sub(_ key: String) -> JSON { self[key] as? JSON ?? [:] }
    func list(_ key: String) -> [JSON] { self[key] as? [JSON] ?? [] }
}
let preview = CommandLine.arguments.contains("--demo")
// Preview screenshots must not inherit the user's settings, quota or pairing status.
let prefs = preview ? UserDefaults(suiteName: "org.hematado.mac.preview")! : UserDefaults.standard
func temp(_ v: Double?) -> String { v.map { String(format: "%.1f°", $0) } ?? "—" }
func humidity(_ v: Double?) -> String { v.map { String(format: "%.0f%%", $0) } ?? "—" }
func tenth(_ v: Double?) -> Int64 { v.map { Int64(($0 * 10).rounded()) } ?? -9999 }
var calendar: Calendar {
    var c = Calendar(identifier: .gregorian)
    if let tz = TimeZone(identifier: prefs.string(forKey: "timezone") ?? "") { c.timeZone = tz }
    return c
}
func formatted(_ d: Date, _ format: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = calendar.timeZone
    f.dateFormat = format
    return f.string(from: d)
}
func dayKey(_ d: Date) -> String { formatted(d, "yyyy-MM-dd") }
func timestamp(_ v: Any?) -> Date? {
    guard let s = v as? String else { return nil }
    return (try? Date(s, strategy: .iso8601.time(includingFractionalSeconds: true)))
        ?? (try? Date(s, strategy: .iso8601))
}
enum Control {
    case temperature(Double)
    case on(Double)
    case off, resume
    var target: Double? {
        switch self {
        case .temperature(let t), .on(let t): return t
        case .off, .resume: return nil
        }
    }
    var requested: Int64 {
        if case .off = self { return 0 }
        return tenth(target)
    }
}
enum Demand: String {
    case heating = "Heating"
    case idle = "Idle"
    case off = "Off"
    case unknown = "Unknown"
    case offline = "Offline"
}
struct Room {
    var id: Int, name: String, air: Double?, rh: Double?, target: Double?
    var online = true, manual = false
    // Current demand comes from the device, independent of the chosen setpoint.
    var heating: Bool?
    var demand: Demand {
        if !online { return .offline }
        if target == nil { return .off }
        guard let heating else { return .unknown }
        return heating ? .heating : .idle
    }
    var restoreKey: String { "lastTarget.\(prefs.integer(forKey: "home")).\(id)" }
    var restore: Double {
        let saved = prefs.double(forKey: restoreKey)
        return min(maxT, max(minT, saved > 0 ? saved : 20))
    }
    var serials = [String]()
    var aid: Int?
    var members = [Int]()
    var sensorDetails: String?
    var minT = 5.0, maxT = 25.0
    // Keep rh as received so a correction never looks like a change at the bridge.
    private(set) var humidityReport: HumiditySample?
    private(set) var humidityChanged = Date.distantPast
    private(set) var repeatedHumidity = false

    mutating func compareHumidity(with previous: Room?, at now: Date) {
        guard let previous, online, previous.online, aid != nil, aid == previous.aid,
            id == previous.id, serials == previous.serials
        else { return }
        repeatedHumidity = rh == previous.rh
        humidityChanged = repeatedHumidity ? previous.humidityChanged : now
        if repeatedHumidity || rh == nil { humidityReport = previous.humidityReport }
    }

    mutating func recordHumidity(from day: Day, roomID: Int, at now: Date) {
        guard id == roomID, online, aid != nil, let sample = day.latestHumidity(at: now),
            sample.time > (humidityReport?.time ?? .distantPast)
        else { return }
        humidityReport = sample
    }

    func humidityCorrection(at now: Date) -> HumiditySample? {
        guard online, aid != nil, let sample = humidityReport, sample.isFresh(at: now) else { return nil }
        if let rh {
            guard repeatedHumidity, sample.time > humidityChanged, abs(sample.value - rh) >= 1 else {
                return nil
            }
        }
        return sample
    }
    var currentHumidity: Double? { humidityCorrection(at: Date())?.value ?? rh }

    static func decode(_ zones: [JSON], _ snapshot: JSON) -> [Room] {
        zones.compactMap { z in
            guard let id = z["id"] as? Int, z["type"] as? String == "HEATING" else { return nil }
            let s = snapshot.sub("zoneStates").sub(String(id))
            let p = s.sub("sensorDataPoints")
            let setting = s.sub("setting")
            let air = number(p.sub("insideTemperature")["celsius"])
            return Room(
                id: id, name: z["name"] as? String ?? "Room \(id)", air: air,
                rh: number(p.sub("humidity")["percentage"]),
                target: setting["power"] as? String == "ON"
                    ? number(setting.sub("temperature")["celsius"]) : nil,
                online: air != nil && s.sub("link")["state"] as? String != "OFFLINE",
                manual: s["overlay"] is JSON,
                heating: number(s.sub("activityDataPoints").sub("heatingPower")["percentage"]).map { $0 > 0 },
                serials: z.list("devices").compactMap { $0["serialNo"] as? String })
        }
    }
}
// Keep each limit latched independently. Missing readings do not re-arm an alert.
struct RoomAlerts {
    private var active = [Int: Int64]()
    private var limits = [Int64]()
    var count: Int { active.count }

    mutating func check(_ rooms: [Room], flags: Int64, bounds: [Int64], stale: Bool = false) -> [(Room, Int64)]
    {
        var retained = flags
        for i in bounds.indices where limits.indices.contains(i) && limits[i] != bounds[i] {
            retained &= ~(1 << i)
        }
        limits = bounds
        var next = [Int: Int64]()
        var events = [(Room, Int64)]()
        for room in rooms where flags != 0 {
            let previous = (active[room.id] ?? 0) & retained
            let values =
                room.online && !stale ? [tenth(room.air), tenth(room.currentHumidity)] : [-9999, -9999]
            let state = ht_alarms(values, values.count, bounds, bounds.count, flags, previous)
            if state != 0 { next[room.id] = state }
            let fresh = state & ~previous
            if fresh != 0 { events.append((room, fresh)) }
        }
        active = next
        return events
    }
}

struct HumiditySample {
    let time: Date
    let value: Double
    func isFresh(at now: Date) -> Bool {
        // One hourly chart refresh plus its 15-minute cache window.
        (0..<4500).contains(now.timeIntervalSince(time)) && calendar.isDate(time, inSameDayAs: now)
    }
}

struct Day {
    static func adjacent(_ day: Date, by step: Int, today: Date = Date(), cal: Calendar = calendar) -> Date? {
        guard let result = cal.date(byAdding: .day, value: step, to: cal.startOfDay(for: day)),
            result <= cal.startOfDay(for: today)
        else { return nil }
        return result
    }
    var cached = false, needsLogin = false
    var legacyWeather = false
    // Seconds since local midnight, end time, degrees Celsius. Slots are single points.
    var outside = [(Double, Double, Double)]()
    var start: Date
    var duration: Double
    var air = [Double](), rh = [Double](), heat = [(Double, Double, Double)](),
        targets = [(Double, Double, Double)]()
    func latestHumidity(at now: Date) -> HumiditySample? {
        guard start == calendar.startOfDay(for: now) else { return nil }
        let elapsed = now.timeIntervalSince(start)
        var latest: HumiditySample?
        for i in stride(from: 0, to: rh.count - 1, by: 2) {
            let offset = rh[i]
            let value = rh[i + 1]
            guard offset >= 0, offset <= elapsed, (0...100).contains(value) else { continue }
            let time = start.addingTimeInterval(offset)
            if time > (latest?.time ?? .distantPast) { latest = HumiditySample(time: time, value: value) }
        }
        return latest
    }
    init(_ date: Date, _ report: JSON = [:]) {
        let interval = calendar.dateInterval(of: .day, for: date)!
        start = interval.start
        duration = interval.duration
        let m = report.sub("measuredData")
        for p in m.sub("insideTemperature").list("dataPoints") {
            if let d = timestamp(p["timestamp"]), let v = number(p.sub("value")["celsius"]) {
                air += [d.timeIntervalSince(start), v]
            }
        }
        let h = m.sub("humidity")
        for p in h.list("dataPoints") {
            if let d = timestamp(p["timestamp"]),
                let v = number(p["value"]) ?? number(p.sub("value")["percentage"])
            {
                rh += [
                    d.timeIntervalSince(start),
                    h["percentageUnit"] as? String == "UNIT_INTERVAL" || v < 1 ? v * 100 : v,
                ]
            }
        }
        let weather = report.sub("weather")
        func degrees(_ value: JSON) -> Double? {
            guard let t = number(value.sub("temperature")["celsius"]), (-90...65).contains(t) else {
                return nil
            }
            return t
        }
        for item in weather.sub("condition").list("dataIntervals") {
            guard let a = timestamp(item["from"]), let b = timestamp(item["to"]),
                let t = degrees(item.sub("value"))
            else { continue }
            let x = max(0, a.timeIntervalSince(start))
            let y = min(duration, b.timeIntervalSince(start))
            if x < y { outside.append((x, y, t)) }
        }
        // Some reports only give weather for a handful of local clock times.
        let cal = calendar
        for (time, raw) in weather.sub("slots").sub("slots") {
            let parts = time.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]),
                (0..<24).contains(h), (0..<60).contains(m), let slot = raw as? JSON,
                let t = degrees(slot),
                let d = cal.date(bySettingHour: h, minute: m, second: 0, of: start, matchingPolicy: .strict)
            else { continue }
            let x = d.timeIntervalSince(start)
            guard x >= 0, x < duration, !outside.contains(where: { $0.0 <= x && x < $0.1 }) else { continue }
            outside.append((x, x, t))
        }
        outside.sort { $0.0 < $1.0 }
        for name in ["callForHeat", "settings"] {
            for p in report.sub(name).list("dataIntervals") {
                guard let a = timestamp(p["from"]), let b = timestamp(p["to"]) else { continue }
                let x = max(0, a.timeIntervalSince(start))
                let y = min(duration, b.timeIntervalSince(start))
                if y <= x { continue }
                if let level = ["LOW": 0.33, "MEDIUM": 0.66, "HIGH": 1.0][p["value"] as? String ?? ""] {
                    heat.append((x, y, level))
                }
                if let t = number(p.sub("value").sub("temperature")["celsius"]) { targets.append((x, y, t)) }
            }
        }
    }
}

// The login Keychain used by ad hoc builds is the file-based Keychain.
// Disable its automatic UI inside HemaTado. Never weaken the item's ACL.
// Serialize calls because this setting is shared by the process.
enum Vault {
    private static let lock = NSLock()
    private static func access<T>(_ action: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
            throw Problem("Keychain unavailable.")
        }
        return try action()
    }
    private static func query(_ name: String) -> JSON {
        let account = prefs.string(forKey: "keychain." + name) ?? name
        return [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "org.hematado.mac",
            kSecAttrAccount as String: account,
        ]
    }
    static func get(_ name: String) throws -> JSON? {
        try access {
            var q = query(name)
            q[kSecReturnData as String] = true
            var item: CFTypeRef?
            let code = SecItemCopyMatching(q as CFDictionary, &item)
            if code == errSecItemNotFound { return nil }
            guard code == errSecSuccess, let data = item as? Data else {
                throw Problem("Sign in to tado° again to restore cloud readings.")
            }
            return try object(data)
        }
    }
    // Reuse a readable entry for the same build. Leave inaccessible items alone.
    static func insert(_ name: String, _ info: JSON) throws {
        try access {
            let value = try bytes(info)
            if let prior = prefs.string(forKey: "keychain." + name), prior.hasPrefix(name + "."),
                UUID(uuidString: String(prior.dropFirst(name.count + 1))) != nil
            {
                let current = query(name)
                var read = current
                read[kSecReturnData as String] = true
                var previous: CFTypeRef?
                let attributes = [kSecValueData as String: value]
                if SecItemCopyMatching(read as CFDictionary, &previous) == errSecSuccess,
                    SecItemUpdate(current as CFDictionary, attributes as CFDictionary) == errSecSuccess
                {
                    return
                }
            }
            let account = name + "." + UUID().uuidString
            var q = query(name)
            q[kSecAttrAccount as String] = account
            q[kSecValueData as String] = value
            q[kSecAttrLabel as String] = "HemaTado " + name
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else {
                throw Problem("Could not save this connection in Keychain.")
            }
            prefs.set(account, forKey: "keychain." + name)
        }
    }
    static func save(_ name: String, _ info: JSON?) throws {
        try access {
            let q = query(name)
            if let info {
                let attributes = [kSecValueData as String: try bytes(info)]
                guard SecItemUpdate(q as CFDictionary, attributes as CFDictionary) == errSecSuccess else {
                    throw Problem("Sign in to tado° again to restore cloud readings.")
                }
            } else {
                let code = SecItemDelete(q as CFDictionary)
                guard code == errSecSuccess || code == errSecItemNotFound else {
                    throw Problem("Could not remove Keychain entry.")
                }
                prefs.removeObject(forKey: "keychain." + name)
            }
        }
    }
}
