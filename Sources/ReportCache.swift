import Foundation

// Only keep the values Day draws. Full server reports also include Home/Away
// intervals and extra sensor data. Don't retain arbitrary server fields.
enum ReportCache {
    static let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("org.hematado.mac/Reports", isDirectory: true)

    // Store the plotted numeric series. Keep the date implied by the
    // file name, in the home's time zone. JSONEncoder rejects nonfinite values.
    private static func chartData(_ day: Day) throws -> Data {
        try JSONEncoder().encode([
            day.air, day.rh,
            day.heat.flatMap { [$0.0, $0.1, $0.2] },
            day.targets.flatMap { [$0.0, $0.1, $0.2] },
            day.outside.flatMap { [$0.0, $0.1, $0.2] },
        ])
    }

    static func load(_ file: URL, _ date: Date) throws -> Day {
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let invalid = Problem("No usable chart data.")
        guard attrs[.type] as? FileAttributeType == .typeRegular,
            attrs[.ownerAccountID] as? UInt32 == getuid(),
            (attrs[.size] as? Int ?? Int.max) <= 4_194_304
        else { throw invalid }
        let data = try Data(contentsOf: file)
        // v0.2.4 and earlier wrote dictionaries. Read them during migration
        // and if the user reopens an older app on the same Mac.
        if data.first == 123 {
            let report = try object(data)
            guard report["measuredData"] is JSON else { throw invalid }
            return Day(date, report)
        }
        let series = try JSONDecoder().decode([[Double]].self, from: data)
        guard (4...5).contains(series.count), series[0].count % 2 == 0, series[1].count % 2 == 0,
            series[2].count % 3 == 0, series[3].count % 3 == 0
        else { throw invalid }
        var day = Day(date)
        day.air = series[0]
        day.rh = series[1]
        func intervals(_ values: [Double], allowPoint: Bool = false) throws -> [(Double, Double, Double)] {
            try stride(from: 0, to: values.count, by: 3).map { i in
                guard values[i] >= 0, values[i] < values[i + 1] || (allowPoint && values[i] == values[i + 1]),
                    values[i + 1] <= day.duration
                else {
                    throw invalid
                }
                return (values[i], values[i + 1], values[i + 2])
            }
        }
        day.heat = try intervals(series[2])
        day.targets = try intervals(series[3])
        day.legacyWeather = series.count == 4
        if !day.legacyWeather {
            guard series[4].count % 3 == 0 else { throw invalid }
            day.outside = try intervals(series[4], allowPoint: true)
        }
        return day
    }

    static func save(_ day: Day, to file: URL, modified: Date? = nil) throws {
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
        try chartData(day).write(to: temp, options: .withoutOverwriting)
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
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.calendar = calendar
        dates.timeZone = calendar.timeZone
        dates.dateFormat = "yyyy-MM-dd"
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
                    guard let date = dates.date(from: String(file.lastPathComponent.suffix(10))),
                        let day = try? load(file, date), !day.legacyWeather
                    else { return }
                    try save(day, to: file, modified: stamp)
                }
            } catch { failure = error }
        }
        if let failure { throw failure }
    }
}
