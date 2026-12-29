import BigInt
import CryptoKit
import Foundation
import Network

// HAP over IP. Only used after an explicit pairing action. No bridge address
// or setup code is compiled into the app. Each request uses a verified session.
private let invalid = Problem("Bridge response could not be verified.")
private func utf(_ s: String) -> Data { Data(s.utf8) }
private func bin<T: FixedWidthInteger>(_ x: T) -> Data { withUnsafeBytes(of: x.littleEndian) { Data($0) } }
private func derive(_ secret: Data, _ label: String, _ info: String? = nil) -> SymmetricKey {
    HKDF<SHA512>.deriveKey(
        inputKeyMaterial: SymmetricKey(data: secret), salt: utf(label + "-Salt"),
        info: utf(info ?? label + "-Info"), outputByteCount: 32)
}
private func seal(_ key: SymmetricKey, _ nonce: Data, _ data: Data, _ aad: Data = Data()) throws -> Data {
    let sealed = try ChaChaPoly.seal(
        data, using: key, nonce: ChaChaPoly.Nonce(data: Data(count: 4) + nonce), authenticating: aad)
    return Data(sealed.ciphertext) + sealed.tag
}
private func unseal(_ key: SymmetricKey, _ nonce: Data, _ data: Data, _ aad: Data = Data()) throws -> Data {
    try ChaChaPoly.open(
        ChaChaPoly.SealedBox(combined: Data(count: 4) + nonce + data), using: key, authenticating: aad)
}
private func tlv(_ fields: (UInt8, Data)...) -> Data {
    var out = Data()
    for (tag, d) in fields {
        for offset in stride(from: 0, to: d.count, by: 255) {
            let count = min(255, d.count - offset)
            out += Data([tag, UInt8(count)]) + d.dropFirst(offset).prefix(count)
        }
    }
    return out
}
private struct Fields {
    var fields = [UInt8: Data]()
    init(_ input: Data) throws {
        let data = Data(input)
        var i = 0
        while i < data.count {
            guard i + 2 <= data.count else { throw invalid }
            let end = i + 2 + Int(data[i + 1])
            guard end <= data.count else { throw invalid }
            fields[data[i], default: Data()].append(data[(i + 2)..<end])
            i = end
        }
        if let code = fields[7]?.first {
            if code == 6 { throw Problem(Bridge.alreadyPaired) }
            if code == 3 || code == 5 || code == 7 {
                throw Problem("Bridge busy or attempts limited. Wait before trying again.")
            }
            throw Problem("Bridge refused pairing. Check the code and pairing status.")
        }
    }
    func get(_ k: UInt8) throws -> Data {
        guard let d = fields[k] else { throw invalid }
        return d
    }
}

final class Bridge {
    let connection: NWConnection
    private var reading: SymmetricKey?, writing: SymmetricKey?
    private var rx: UInt64 = 0, tx: UInt64 = 0
    private var buffer = Data()
    private static let crlf = Data([13, 10])
    private static let io = DispatchQueue(label: "org.hematado.network")
    // Browse the generic service type first. Never send a query containing
    // the saved home bridge name to a network that hasn't advertised it.
    private static func nearby(named expected: String?, timeout: Double) throws -> [NWBrowser.Result] {
        let discovery = NWBrowser(for: .bonjourWithTXTRecord(type: "_hap._tcp", domain: "local."), using: .tcp)
        let signal = DispatchSemaphore(value: 0)
        let matches: @Sendable (NWBrowser.Result) -> Bool = { result in
            guard case .service(let name, _, _, _) = result.endpoint else { return false }
            if let expected { return name == expected }
            return name.hasPrefix("tado Internet Bridge")
        }
        discovery.browseResultsChangedHandler = { results, _ in
            if results.contains(where: matches) { signal.signal() }
        }
        discovery.stateUpdateHandler = { state in
            if case .failed = state { signal.signal() }
        }
        discovery.start(queue: io)
        defer { discovery.cancel() }
        guard signal.wait(timeout: .now() + timeout) == .success else {
            throw Problem("No matching tado° bridge found on this network.")
        }
        if expected == nil { Thread.sleep(forTimeInterval: 0.35) }
        return io.sync { discovery.browseResults.filter(matches) }
    }
    static func advertisedEndpoint(_ name: String, timeout: Double) throws -> NWEndpoint {
        let results = try nearby(named: name, timeout: timeout)
        for result in results {
            guard case .service(let advertised, let type, let domain, let interface) = result.endpoint,
                let network = interface ?? result.interfaces.first
            else { continue }
            return .service(name: advertised, type: type, domain: domain, interface: network)
        }
        throw Problem("Bridge unreachable.")
    }
    static func locate() throws -> String {
        let results = try nearby(named: nil, timeout: 5)
        let matches = Set(
            results.compactMap { result -> String? in
                if case .service(let name, _, _, _) = result.endpoint { return name }
                return nil
            })
        guard matches.count == 1, let name = matches.first else {
            throw Problem("Expected one tado° Internet Bridge.")
        }
        for result in results {
            if case .service(let found, _, _, _) = result.endpoint, found == name,
                case .bonjour(let txt) = result.metadata, let sf = txt["sf"], let flags = Int(sf)
            {
                try checkPairing(flags)
            }
        }
        return name
    }
    static let alreadyPaired =
        "Bridge already paired. Unpair in the original app before entering the code again."
    static func checkPairing(_ flags: Int) throws {
        if flags & 1 == 0 { throw Problem(alreadyPaired) }
    }
    static func setupCode(_ input: String) -> String? {
        let digits: [Character] = Array(input).filter { $0 != "-" && !$0.isWhitespace }
        guard digits.count == 8, digits.allSatisfy({ "0123456789".contains($0) }) else { return nil }
        return [String(digits[0..<3]), String(digits[3..<5]), String(digits[5..<8])].joined(separator: "-")
    }
    init(_ service: String, simulator: Bool = false, connectTimeout: Double = 1.5) throws {
        let ep: NWEndpoint =
            simulator
            ? .hostPort(host: "127.0.0.1", port: 51836)
            : try Self.advertisedEndpoint(service, timeout: connectTimeout)
        connection = NWConnection(to: ep, using: .tcp)
        let gate = DispatchSemaphore(value: 0)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: gate.signal()
            default: break
            }
        }
        connection.start(queue: Self.io)
        guard gate.wait(timeout: .now() + connectTimeout) == .success, case .ready = connection.state else {
            connection.cancel()
            throw Problem("Bridge unreachable.")
        }
    }
    deinit { connection.cancel() }
    private func receive(_ n: Int) throws -> Data {
        final class Packet: @unchecked Sendable { var data: Data? }
        let p = Packet()
        let gate = DispatchSemaphore(value: 0)
        connection.receive(minimumIncompleteLength: n, maximumLength: n) { d, _, _, _ in
            p.data = d
            gate.signal()
        }
        guard gate.wait(timeout: .now() + 5) == .success, let d = p.data, d.count == n else { throw invalid }
        return Data(d)
    }
    private func fill(_ count: Int) throws {
        while buffer.count < count {
            if let reading {
                let aad = try receive(2)
                let n = Int(aad[0]) + Int(aad[1]) * 256
                guard (1...1024).contains(n) else { throw invalid }
                buffer += try unseal(reading, bin(rx), receive(n + 16), aad)
                rx += 1
            } else {
                // Plaintext handshake headers are short. Read available bytes together.
                final class Part: @unchecked Sendable { var data: Data? }
                let p = Part()
                let gate = DispatchSemaphore(value: 0)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { d, _, _, _ in
                    p.data = d
                    gate.signal()
                }
                guard gate.wait(timeout: .now() + 6) == .success, let d = p.data, !d.isEmpty else {
                    throw invalid
                }
                buffer += d
            }
        }
    }
    private func take(_ n: Int) throws -> Data {
        guard (0...2_097_152).contains(n) else { throw invalid }
        try fill(n)
        let data = Data(buffer.prefix(n))
        buffer.removeFirst(n)
        return data
    }
    private func line() throws -> String {
        while buffer.count < 16384 {
            if let range = buffer.range(of: Self.crlf) {
                let data = try take(range.upperBound - buffer.startIndex)
                return String(decoding: data.dropLast(2), as: UTF8.self)
            }
            try fill(buffer.count + 1)
        }
        throw invalid
    }
    private func http(_ method: String, _ path: String, _ body: Data = Data()) throws -> Data {
        let type = path == "/pairings" || path.hasPrefix("/pair-") ? "pairing+tlv8" : "hap+json"
        let request =
            utf(
                "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/\(type)\r\nContent-Length: \(body.count)\r\n\r\n"
            ) + body
        var wire = Data()
        if let writing {
            guard request.count <= 1024 else { throw invalid }
            let aad = bin(UInt16(request.count))
            wire = try aad + seal(writing, bin(tx), request, aad)
            tx += 1
        } else {
            wire = request
        }
        connection.send(content: wire, completion: .idempotent)
        let status = try line().split(separator: " ")
        guard status.count > 1, ["200", "204"].contains(status[1]) else {
            throw Problem("Bridge rejected the request. Refresh to confirm the setting.")
        }
        var length = 0
        var chunked = false
        var complete = false
        for _ in 0..<64 {
            let h = try line().lowercased()
            if h.isEmpty {
                complete = true
                break
            }
            if h.hasPrefix("content-length:") {
                length = Int(h.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? -1
            }
            if h.hasPrefix("transfer-encoding:") && h.contains("chunked") { chunked = true }
        }
        guard complete else { throw invalid }
        if !chunked { return try take(length) }
        var result = Data()
        while result.count < 2_097_152 {
            guard let size = Int(try line(), radix: 16), size >= 0, size <= 2_097_152 - result.count else {
                throw invalid
            }
            result += try take(size)
            guard try line() == "" else { throw invalid }
            if size == 0 { return result }
        }
        throw invalid
    }
    private func step(_ path: String, _ state: UInt8, _ data: Data) throws -> Fields {
        let f = try Fields(http("POST", path, tlv((6, Data([state]))) + data))
        guard try f.get(6) == Data([state + 1]) else { throw invalid }
        return f
    }
    // Standard HomeKit SRP-6a, RFC 5054 3072-bit group, SHA-512.
    private func setup(_ pin: String) throws -> Data {
        let group = BigUInt(
            "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3BE39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF",
            radix: 16)!
        let g = BigUInt(5)
        func hash(_ d: Data) -> Data { Data(SHA512.hash(data: d)) }
        func padded(_ x: BigUInt) -> Data {
            let d = x.serialize()
            return Data(count: 384 - d.count) + d
        }
        let m2 = try step("/pair-setup", 1, tlv((0, Data([0]))))
        let salt = try m2.get(2)
        let server = try m2.get(3)
        guard salt.count == 16, server.count == 384 else { throw invalid }
        let b = BigUInt(server)
        guard b > 0, b < group else { throw invalid }
        let secret = BigUInt(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        let pub = padded(g.power(secret, modulus: group))
        let k = BigUInt(hash(group.serialize() + padded(g)))
        let u = BigUInt(hash(pub + server))
        guard !u.isZero else { throw invalid }
        let x = BigUInt(hash(salt + hash(utf("Pair-Setup:" + pin))))
        let base = (b + group) - ((k * g.power(x, modulus: group)) % group)
        guard !base.isMultiple(of: group) else { throw invalid }
        let key = hash(padded(base.power(secret + u * x, modulus: group)))
        let xor = Data(zip(hash(group.serialize()), hash(g.serialize())).map { $0 ^ $1 })
        let proof = hash(xor + hash(utf("Pair-Setup")) + salt + pub + server + key)
        let m4 = try step("/pair-setup", 3, tlv((3, pub), (4, proof)))
        guard try SHA512.hash(data: pub + proof + key) == m4.get(4) else { throw invalid }
        return key
    }
    func pair(_ pin: String, _ name: String) throws -> JSON {
        let secret = try setup(pin)
        let key = derive(secret, "Pair-Setup-Encrypt")
        let identity = Curve25519.Signing.PrivateKey()
        let id = utf(UUID().uuidString)
        let pub = identity.publicKey.rawRepresentation
        func signing(_ who: String) -> Data {
            derive(secret, "Pair-Setup-" + who + "-Sign").withUnsafeBytes { Data($0) }
        }
        let signature = try identity.signature(for: signing("Controller") + id + pub)
        let message = tlv((1, id), (3, pub), (10, signature))
        let m6 = try step("/pair-setup", 5, tlv((5, seal(key, utf("PS-Msg05"), message))))
        let inner = try Fields(unseal(key, utf("PS-Msg06"), m6.get(5)))
        let aid = try inner.get(1)
        let apk = try inner.get(3)
        guard
            try Curve25519.Signing.PublicKey(rawRepresentation: apk).isValidSignature(
                inner.get(10), for: signing("Accessory") + aid + apk)
        else { throw invalid }
        return [
            "service": name, "id": id.base64EncodedString(),
            "private": identity.rawRepresentation.base64EncodedString(),
            "aid": aid.base64EncodedString(), "public": apk.base64EncodedString(),
        ]
    }
    func verify(_ info: JSON) throws {
        func data(_ name: String) throws -> Data {
            guard let s = info[name] as? String, let d = Data(base64Encoded: s) else { throw invalid }
            return d
        }
        let local = Curve25519.KeyAgreement.PrivateKey()
        let pub = local.publicKey.rawRepresentation
        let m2 = try step("/pair-verify", 1, tlv((3, pub)))
        let remote = try m2.get(3)
        let secret = try local.sharedSecretFromKeyAgreement(
            with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: remote)
        ).withUnsafeBytes { Data($0) }
        let key = derive(secret, "Pair-Verify-Encrypt")
        let f = try Fields(unseal(key, utf("PV-Msg02"), m2.get(5)))
        let aid = try f.get(1)
        let pk = try Curve25519.Signing.PublicKey(rawRepresentation: data("public"))
        guard try aid == data("aid"), try pk.isValidSignature(f.get(10), for: remote + aid + pub) else {
            throw invalid
        }
        let id = try data("id")
        let sk = try Curve25519.Signing.PrivateKey(rawRepresentation: data("private"))
        let message = try tlv((1, id), (10, sk.signature(for: pub + id + remote)))
        _ = try step("/pair-verify", 3, tlv((5, seal(key, utf("PV-Msg03"), message))))
        reading = derive(secret, "Control", "Control-Read-Encryption-Key")
        writing = derive(secret, "Control", "Control-Write-Encryption-Key")
    }
    func remove(_ info: JSON) throws {
        guard let id = Data(base64Encoded: info["id"] as? String ?? "") else { throw invalid }
        _ = try step("/pairings", 1, tlv((0, Data([4])), (1, id)))
    }
    func snapshot() throws -> [JSON] { try object(http("GET", "/accessories")).list("accessories") }
    func set(_ room: Room, _ command: Control) throws {
        guard let aid = room.aid else { throw invalid }
        let list = try snapshot()
        guard let match = Self.match(list, [room]).first, match.aid == aid, match.members == room.members,
            match.online,
            let acc = list.first(where: { $0["aid"] as? Int == aid })
        else { throw invalid }
        let c = Self.chars(acc)
        var fields = [JSON]()
        func append(_ characteristic: String, _ value: Any) throws {
            guard let iid = c[characteristic]?["iid"] as? Int else { throw invalid }
            fields.append(["aid": aid, "iid": iid, "value": value])
        }
        // TargetHeatingCoolingState (33) is distinct from TargetTemperature (35).
        switch command {
        case .off: try append("33", 0)
        case .on(let t), .temperature(let t):
            guard t >= match.minT, t <= match.maxT else { throw invalid }
            if match.target == nil { try append("33", 1) }
            try append("35", t)
        case .resume: throw invalid
        }
        _ = try http("PUT", "/characteristics", bytes(["characteristics": fields]))
    }
    private static func hapType(_ value: Any?) -> UInt32? {
        guard let value = value as? String else { return nil }
        let pieces = value.split(separator: "-", maxSplits: 1)
        guard let prefix = pieces.first,
            pieces.count == 1 || pieces[1].uppercased() == "0000-1000-8000-0026BB765291"
        else { return nil }
        return UInt32(prefix, radix: 16)
    }
    static func chars(_ a: JSON) -> [String: JSON] {
        var attrs = [String: JSON]()
        for s in a.list("services") {
            let service = hapType(s["type"])
            for c in s.list("characteristics") {
                guard let v = hapType(c["type"]) else { continue }
                // A battery or auxiliary sensor's status must not disable the thermostat.
                if (v == 0x75 || v == 0x77 || v == 0x33 || v == 0x35 || v == 0xF) && service != 0x4A {
                    continue
                }
                let key = String(v, radix: 16, uppercase: true)
                if service == 0x4A || attrs[key] == nil { attrs[key] = c }
            }
        }
        return attrs
    }
    // After quick retries, keep looking for the paired bridge at the normal
    // local cadence, independently of cloud requests and their quota.
    static func retryDelay(attempt: Int, limit: Int, visible: Bool, alerts: Int64, immediate: Bool)
        -> TimeInterval?
    {
        let normal = ht_interval(1, alerts, visible ? 1 : 0, 0, 0)
        guard normal > 0, limit > 0 else { return nil }
        if immediate { return 0.1 }
        let quick: [TimeInterval] = [3, 8, 15, 30, 60]
        return attempt < min(limit, quick.count) ? quick[attempt] : Double(normal)
    }
    static func match(_ list: [JSON], _ rooms: [Room]) -> [Room] {
        // Extract each device's characteristics once, not once per room.
        typealias Thermostat = (aid: Int, attributes: [String: JSON], device: JSON)
        let thermostats = list.compactMap { a -> Thermostat? in
            let c = chars(a)
            guard let aid = a["aid"] as? Int, c["11"] != nil, c["35"] != nil, c["33"] != nil else { return nil }
            return (aid, c, a)
        }
        func serial(_ a: Thermostat) -> String {
            (a.attributes["30"]?["value"] as? String ?? "").uppercased()
        }
        let assigned = Set(rooms.flatMap { $0.serials.map { $0.uppercased() } })
        let matches: [Room] = rooms.compactMap { room in
            let order = room.serials.map { $0.uppercased() }.filter { !$0.isEmpty }
            var group = thermostats.filter { order.contains(serial($0)) }
            if group.isEmpty {
                // A name alone must identify exactly one unclaimed accessory.
                group = thermostats.filter { a in
                    !assigned.contains(serial(a))
                        && a.device.list("services").contains { service in
                            service.list("characteristics").contains { c in
                                guard hapType(c["type"]) == 0x23, let name = c["value"] as? String else {
                                    return false
                                }
                                return name.trimmingCharacters(in: .whitespacesAndNewlines)
                                    .caseInsensitiveCompare(room.name) == .orderedSame
                            }
                        }
                }
                guard group.count == 1 else { return nil }
            } else {
                // Multiple valves in a tado° zone all expose a thermostat. Only group
                // distinct serials from the cached zone. Never rely on discovery order.
                guard Set(group.map(serial)).count == group.count else { return nil }
                group.sort { order.firstIndex(of: serial($0))! < order.firstIndex(of: serial($1))! }
            }
            guard let primary = group.first else { return nil }
            var r = room
            r.aid = primary.aid
            r.members = group.map { $0.aid }
            // The zone leader controls the heat. Prefer a single room sensor for
            // both measurements, regardless of cached order or discovery order.
            func isRoomSensor(_ id: String) -> Bool {
                id.hasPrefix("RU") || id.hasPrefix("SU")
            }
            let walls = order.filter(isRoomSensor)
            var source = primary
            if walls.count == 1 {
                // A missing wall sensor should not silently switch alerts to a valve.
                guard let wall = group.first(where: { serial($0) == walls[0] }) else { return nil }
                source = wall
            }
            var valve = 0
            var details = [String]()
            for device in group {
                let name: String
                switch serial(device).prefix(2) {
                case "RU": name = "Wall thermostat"
                case "SU": name = "Wireless temperature sensor"
                case "VA":
                    valve += 1
                    name = "Radiator valve \(valve)"
                default: name = "Thermostat"
                }
                let air = number(device.attributes["11"]?["value"])
                let rh = number(device.attributes["10"]?["value"]).flatMap { (0...100).contains($0) ? $0 : nil }
                let selected = device.aid == source.aid
                if selected {
                    r.air = air
                    r.rh = rh
                }
                let prefix = selected ? "Using " : ""
                details.append("\(prefix)\(name) · \(temp(air))C · \(humidity(rh))")
            }
            r.sensorDetails = details.joined(separator: "\n")
            r.online = true
            r.heating = false
            for member in group {
                let c = member.attributes
                guard number(c["11"]?["value"]) != nil, let t = number(c["35"]?["value"]),
                    let mode = number(c["33"]?["value"])
                else { return nil }
                let target = mode == 0 ? nil : t
                if member.aid == primary.aid { r.target = target }
                guard target == r.target else { return nil }
                if let state = number(c["F"]?["value"]) {
                    if state == 1 { r.heating = true }
                } else if r.heating != true {
                    r.heating = nil
                }
                if number(c["75"]?["value"]) == 0 || number(c["77"]?["value"]) == 1 { r.online = false }
                r.minT = max(r.minT, number(c["35"]?["minValue"]) ?? 5)
                r.maxT = min(r.maxT, number(c["35"]?["maxValue"]) ?? 25)
            }
            guard r.minT <= r.maxT else { return nil }
            return r
        }
        let members = matches.flatMap { $0.members }
        guard Set(members).count == members.count else { return [] }
        return matches
    }
}
