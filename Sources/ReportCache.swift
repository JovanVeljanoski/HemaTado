import Foundation

// Only keep the values Day draws. Full server reports also include Home/Away
// intervals and extra sensor data. Don't retain arbitrary server fields.
enum ReportCache {
    static let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("org.hematado.mac/Reports", isDirectory: true)

    private static func chartData(_ report: JSON) throws -> Data {
        let sensors = report.sub("measuredData")
        func points(_ name: String) -> [JSON] {
            sensors.sub(name).list("dataPoints").compactMap { p -> JSON? in
                guard let time = p["timestamp"] as? String, timestamp(time) != nil else { return nil }
                if name == "insideTemperature", let v = number(p.sub("value")["celsius"]) {
                    return ["timestamp": time, "value": ["celsius": v]]
                }
                guard name == "humidity", let v = number(p["value"]) ?? number(p.sub("value")["percentage"])
                else { return nil }
                return ["timestamp": time, "value": v]
            }
        }
        func intervals(_ name: String) -> [JSON] {
            report.sub(name).list("dataIntervals").compactMap { p -> JSON? in
                guard let a = p["from"] as? String, let b = p["to"] as? String,
                    timestamp(a) != nil, timestamp(b) != nil
                else { return nil }
                if name == "callForHeat", let level = p["value"] as? String,
                    ["LOW", "MEDIUM", "HIGH"].contains(level)
                {
                    return ["from": a, "to": b, "value": level]
                }
                guard name == "settings", let t = number(p.sub("value").sub("temperature")["celsius"]) else {
                    return nil
                }
                return ["from": a, "to": b, "value": ["temperature": ["celsius": t]]]
            }
        }
        var humidity: JSON = ["dataPoints": points("humidity")]
        if sensors.sub("humidity")["percentageUnit"] as? String == "UNIT_INTERVAL" {
            humidity["percentageUnit"] = "UNIT_INTERVAL"
        }
        let measured: JSON = [
            "insideTemperature": ["dataPoints": points("insideTemperature")], "humidity": humidity,
        ]
        return try bytes([
            "measuredData": measured, "callForHeat": ["dataIntervals": intervals("callForHeat")],
            "settings": ["dataIntervals": intervals("settings")],
        ])
    }

    static func save(_ report: JSON, to file: URL, modified: Date? = nil) throws {
        let fm = FileManager.default
        let folder = file.deletingLastPathComponent()
        try fm.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attrs = try fm.attributesOfItem(atPath: folder.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
            attrs[.ownerAccountID] as? UInt32 == getuid()
        else { throw Problem("Invalid report folder.") }
        if attrs[.posixPermissions] as? Int != 0o700 {
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        let temp = folder.appendingPathComponent(UUID().uuidString)
        try chartData(report).write(to: temp, options: .withoutOverwriting)
        defer { try? fm.removeItem(at: temp) }
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        if let modified { attributes[.modificationDate] = modified }
        try fm.setAttributes(attributes, ofItemAtPath: temp.path)
        guard rename(temp.path, file.path) == 0 else { throw Problem("Could not save chart.") }
    }

    // Run once on the same queue as report requests. Preserve freshness so
    // incomplete days are never treated as complete after migration.
    static func migrate(in folder: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return }
        guard try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory else {
            return
        }
        var failure: Error?
        for file in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            guard
                file.lastPathComponent.range(of: #"^\d+-\d+-\d{4}-\d{2}-\d{2}$"#, options: .regularExpression)
                    != nil
            else { continue }
            do {
                let attrs = try fm.attributesOfItem(atPath: file.path)
                guard attrs[.type] as? FileAttributeType == .typeRegular,
                    let stamp = attrs[.modificationDate] as? Date
                else { continue }
                try autoreleasepool {
                    let report = try object(Data(contentsOf: file))
                    try save(report, to: file, modified: stamp)
                }
            } catch { failure = error }
        }
        if let failure { throw failure }
    }
}
