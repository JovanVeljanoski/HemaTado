import AppKit
import Foundation

// Authentication and room requests carry credentials. A redirect must never
// replay a token form or a thermostat command at another destination.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

// Readings and reports use separate background queues. Serialize token rotation.
final class Cloud {
    let client = "1bb50063-6b0c-4d11-bd99-387f4a91cc46"
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()
    // The tado° header can omit the refill time or list it before the balance.
    // In the absence of a refill time, retry a low balance once after a day.
    static func recordBudget(_ header: String, in defaults: UserDefaults = prefs, now: Date = Date()) {
        var balance: Int?
        var seconds: Int?
        for field in header.split(separator: ";") {
            let pair = field.trimmingCharacters(in: .whitespaces).split(separator: "=")
            guard pair.count == 2, let value = Int(pair[1]), value >= 0 else { continue }
            if pair[0] == "r" { balance = value }
            if pair[0] == "t" { seconds = value }
        }
        guard let balance else { return }
        let prior = defaults.object(forKey: "reset") as? Date
        if let seconds {
            defaults.set(now.addingTimeInterval(Double(min(seconds, 86400))), forKey: "reset")
        } else if (prior ?? .distantPast) <= now {
            defaults.set(now.addingTimeInterval(86400), forKey: "reset")
        }
        defaults.set(balance, forKey: "left")
    }
    static func budget(in defaults: UserDefaults = prefs, now: Date = Date()) -> (left: Int, reset: Double) {
        let left = defaults.integer(forKey: "left")
        if let reset = defaults.object(forKey: "reset") as? Date {
            if reset <= now { return (100, 86400) }
            return (left, min(86400, reset.timeIntervalSince(now)))
        }
        if left <= 12 { defaults.set(now.addingTimeInterval(86400), forKey: "reset") }
        return (left, 86400)
    }
    static func pollDelay(
        since last: Date, local: Bool, visible: Bool, alerts: Int64,
        budget: (left: Int, reset: Double), now: Date = Date()
    ) -> TimeInterval? {
        guard visible || alerts != 0 else { return nil }
        let interval = ht_interval(
            local ? 1 : 0, alerts, visible ? 1 : 0,
            Int64(budget.left), Int64(max(1, budget.reset)))
        if interval == 0 { return ceil(budget.reset) + 1 }
        return max(0, Double(interval) - max(0, now.timeIntervalSince(last)))
    }
    static var automaticAllowed: Bool { budget().left > 12 }
    private let rotation = NSLock()
    var home: Int { prefs.integer(forKey: "home") }
    var path: String { "/homes/\(home)" }
    func request(_ req: URLRequest) throws -> (Int, Data) {
        let signal = DispatchSemaphore(value: 0)
        final class Response: @unchecked Sendable { var data = Data(), status = 0 }
        let result = Response()
        let task = Self.session.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse {
                result.status = http.statusCode
                result.data = data ?? Data()
                if let rate = http.value(forHTTPHeaderField: "ratelimit") { Self.recordBudget(rate) }
            }
            signal.signal()
        }
        task.resume()
        guard signal.wait(timeout: .now() + 26) == .success else {
            task.cancel()
            throw Problem("Connection timed out.")
        }
        if (300...399).contains(result.status) { throw Problem("Unexpected redirect from tado°.") }
        if result.status == 0 { throw Problem("Connection failed. Check your network and retry.") }
        return (result.status, result.data)
    }
    func oauth(_ endpoint: String, _ fields: [String: String]) throws -> JSON {
        var q = URLRequest(url: URL(string: "https://login.tado.com/oauth2/" + endpoint)!, timeoutInterval: 15)
        q.httpMethod = "POST"
        q.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        q.httpBody = Data(
            (fields.merging(["client_id": client]) { $1 }).map {
                $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")
            }.joined(separator: "&").utf8)
        let (status, data) = try request(q)
        guard status == 200 || status == 400 else {
            throw Problem("tado° sign-in unavailable. Try again shortly.")
        }
        return try object(data)
    }
    func store(_ j: JSON, old: String? = nil) throws -> String {
        guard let token = j["access_token"] as? String, let refresh = j["refresh_token"] as? String ?? old
        else {
            if j["error"] as? String == "invalid_grant" {
                if old != nil { try Vault.save("cloud", nil) }
                throw Problem("Sign in to tado° again.")
            }
            throw Problem("tado° could not renew the session. Try refreshing shortly.")
        }
        let saved: JSON = [
            "access": token, "refresh": refresh,
            "until": Date().timeIntervalSince1970 + (number(j["expires_in"]) ?? 600) - 45,
        ]
        if old == nil {
            // Do not mix a different tado° account with the saved home's bridge.
            if home != 0 {
                var check = URLRequest(url: URL(string: "https://my.tado.com/api/v2/me")!, timeoutInterval: 12)
                check.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                let (status, data) = try request(check)
                guard status == 200,
                    try object(data).list("homes").contains(where: { $0["id"] as? Int == home })
                else {
                    throw Problem("Sign in with the account for your original tado° home.")
                }
            }
            try Vault.insert("cloud", saved)
        } else {
            try Vault.save("cloud", saved)
        }
        return token
    }
    func login(_ show: @escaping (String) -> Void) throws {
        let j = try oauth("device_authorize", ["scope": "offline_access"])
        guard let code = j["device_code"] as? String, let text = j["verification_uri_complete"] as? String,
            let url = URL(string: text), url.scheme == "https", url.host == "login.tado.com", url.user == nil,
            url.password == nil, (url.port ?? 443) == 443
        else { throw Problem("Couldn’t start tado° sign-in.") }
        DispatchQueue.main.async {
            show(j["user_code"] as? String ?? "")
            NSWorkspace.shared.open(url)
        }
        var wait = min(60, max(3, number(j["interval"]) ?? 5))
        let expires = Date().addingTimeInterval(min(900, number(j["expires_in"]) ?? 300))
        while Date() < expires {
            Thread.sleep(forTimeInterval: min(wait, max(0, expires.timeIntervalSinceNow)))
            guard Date() < expires else { break }
            let r = try oauth(
                "token", ["grant_type": "urn:ietf:params:oauth:grant-type:device_code", "device_code": code])
            switch r["error"] as? String {
            case "authorization_pending": continue
            case "slow_down": wait += 5
            case nil:
                rotation.lock()
                defer { rotation.unlock() }
                _ = try store(r)
                return
            default: throw Problem("Sign-in was declined or expired. Try again.")
            }
        }
        throw Problem("Sign-in expired. Try again.")
    }
    private func bearer(_ retry: Bool) throws -> String {
        rotation.lock()
        defer { rotation.unlock() }
        guard let saved = try Vault.get("cloud"), let refresh = saved["refresh"] as? String else {
            throw Problem("Sign in to tado° first.")
        }
        let token: String
        if !retry, let access = saved["access"] as? String,
            (number(saved["until"]) ?? 0) > Date().timeIntervalSince1970
        {
            token = access
        } else {
            token = try store(
                oauth("token", ["grant_type": "refresh_token", "refresh_token": refresh]), old: refresh)
        }
        return token
    }
    func api(_ route: String, method: String = "GET", body: JSON? = nil, retry: Bool = false) throws -> Data {
        let token = try bearer(retry)
        var q = URLRequest(url: URL(string: "https://my.tado.com/api/v2" + route)!, timeoutInterval: 12)
        q.httpMethod = method
        q.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body {
            q.httpBody = try bytes(body)
            q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (status, data) = try request(q)
        if status == 401 && !retry { return try api(route, method: method, body: body, retry: true) }
        if status == 429 { throw Problem("Daily tado° request limit reached.") }
        if status == 403 && route.contains("dayReport") {
            throw Problem("This day is unavailable on your plan.")
        }
        guard (200...299).contains(status) else { throw Problem("tado° returned \(status). Try refreshing.") }
        return data
    }
    func rooms() throws -> [Room] {
        if home == 0 {
            let me = try object(api("/me"))
            guard let id = me.list("homes").first?["id"] as? Int else { throw Problem("No tado° home found.") }
            let meta = try object(api("/homes/\(id)"))
            prefs.set(meta["dateTimeZone"] as? String, forKey: "timezone")
            prefs.set(id, forKey: "home")
        }
        var zones = prefs.array(forKey: "rooms") as? [JSON] ?? []
        if zones.isEmpty || Date().timeIntervalSince1970 - prefs.double(forKey: "zonesTime") > 86400 {
            guard let raw = try JSONSerialization.jsonObject(with: api(path + "/zones")) as? [JSON] else {
                throw Problem("No room data.")
            }
            zones = raw.filter { $0["type"] as? String == "HEATING" }.map { z in
                [
                    "id": z["id"] as? Int ?? 0, "name": z["name"] as? String ?? "Room", "type": "HEATING",
                    // Keep the zone leader first for controls. Bridge.match selects the sensor separately.
                    "devices": z.list("devices").sorted {
                        func leader(_ d: JSON) -> Bool {
                            (d["duties"] as? [String])?.contains("ZONE_LEADER") == true
                        }
                        return leader($0) && !leader($1)
                    }.compactMap {
                        ($0["serialNo"] as? String).map { ["serialNo": $0] }
                    },
                ]
            }
            prefs.set(zones, forKey: "rooms")
            prefs.set(Date().timeIntervalSince1970, forKey: "zonesTime")
        }
        let result = try Room.decode(zones, object(api(path + "/zoneStates")))
        if result.isEmpty { throw Problem("No V3 heating rooms found.") }
        return result
    }
    static func overlay(_ action: Control) -> JSON? {
        var setting: JSON = ["type": "HEATING"]
        let duration: String
        switch action {
        case .resume: return nil
        case .off:
            setting["power"] = "OFF"
            duration = "MANUAL"
        case .on: duration = "MANUAL"
        case .temperature: duration = "NEXT_TIME_BLOCK"
        }
        if let t = action.target {
            setting["power"] = "ON"
            setting["temperature"] = ["celsius": t]
        }
        return ["type": "MANUAL", "setting": setting, "termination": ["typeSkillBasedApp": duration]]
    }
    func change(_ room: Room, _ action: Control) throws {
        let url = path + "/zones/\(room.id)/overlay"
        if let body = Self.overlay(action) {
            _ = try api(url, method: "PUT", body: body)
        } else {
            _ = try api(url, method: "DELETE")
        }
    }
    func report(_ id: Int, _ d: Date, explicit: Bool, outside: Bool) throws -> Day {
        let dateKey = dayKey(d)
        let key = "\(home)-\(id)-" + dateKey
        let file = ReportCache.directory.appendingPathComponent(key)
        let saved =
            (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? .distantPast
        let end = calendar.dateInterval(of: .day, for: d)!.end
        if ht_report(
            Int64(Date().timeIntervalSince1970), Int64(end.timeIntervalSince1970),
            Int64(saved.timeIntervalSince1970), Int64(Self.budget().left), explicit ? 1 : 0) == 0
        {
            if var cached = try? ReportCache.load(file, d),
                !(cached.legacyWeather && outside && explicit && Self.automaticAllowed)
            {
                cached.cached = saved < end && Date().timeIntervalSince(saved) > 900
                return cached
            }
            if !explicit { throw Problem("Saving requests for controls. Use Refresh to load.") }
        }
        do {
            let data = try api(path + "/zones/\(id)/dayReport?date=" + dateKey)
            let j = try object(data)
            guard j["measuredData"] is JSON else { throw Problem("No daily measurements available.") }
            let day = Day(d, j)
            try? ReportCache.save(day, to: file)
            return day
        } catch {
            if var cached = try? ReportCache.load(file, d) {
                cached.cached = true
                cached.needsLogin = error.localizedDescription.hasPrefix("Sign in")
                return cached
            }
            throw error
        }
    }
}
