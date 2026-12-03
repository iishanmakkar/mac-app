import Foundation
import SQLite3

struct StorageFailure: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}
// SQLite serializes access to this connection. The handle is fixed after initialization.
final class History: @unchecked Sendable {
    private var db: OpaquePointer?
    init(_ directory: URL) throws {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        do {
            guard sqlite3_open_v2(directory.appendingPathComponent("history.sqlite").path,&db,SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,nil) == SQLITE_OK else { throw failure() }
            sqlite3_busy_timeout(db,1500)
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA journal_size_limit=262144")
            try execute("CREATE TABLE IF NOT EXISTS history (type TEXT NOT NULL, time REAL NOT NULL, body TEXT NOT NULL)")
            try execute("CREATE INDEX IF NOT EXISTS history_lookup ON history(type,time)")
            try pruneSamples()
        } catch {
            sqlite3_close(db)
            db = nil
            throw error
        }
    }
    deinit { sqlite3_close(db) }
    func pruneSamples(now: Date = Date()) throws {
        let cutoff = now.addingTimeInterval(-90 * 86400).timeIntervalSince1970
        try execute("DELETE FROM history WHERE type='sample' AND time < \(cutoff)")
    }
    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else { throw failure() }
    }
    private func failure() -> StorageFailure { StorageFailure(reason:String(cString:sqlite3_errmsg(db))) }
    private func bind(_ s: String, _ stmt: OpaquePointer?, _ index: Int32) {
        sqlite3_bind_text(stmt,index,s,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))
    }
    func add<T:Encodable>(_ object: T, _ type: String, at date: Date) throws {
        let json = String(decoding:try JSONEncoder().encode(object),as:UTF8.self)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,"INSERT INTO history VALUES(?,?,?)",-1,&stmt,nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(stmt) }
        bind(type,stmt,1); sqlite3_bind_double(stmt,2,date.timeIntervalSince1970); bind(json,stmt,3)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
    }
    func batteryReport(since date: Date) throws -> String {
        var report = DrainHistory()
        try forEachSample(since:date) { report.append($0) }
        return report.summary()
    }
    func wearReport(since date: Date) throws -> String {
        var report = BatteryWearHistory()
        try forEachSample(since:date) { report.append($0) }
        return report.summary()
    }
    private func forEachSample(since date: Date, _ visit: (Sample) -> Void) throws {
        var stmt: OpaquePointer?
        let sql = "SELECT body FROM history WHERE type='sample' AND time>=? ORDER BY time,rowid"
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt,1,date.timeIntervalSince1970)
        let decoder = JSONDecoder()
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                let data = Data(bytes:sqlite3_column_blob(stmt,0),count:Int(sqlite3_column_bytes(stmt,0)))
                visit(try decoder.decode(Sample.self,from:data))
            case SQLITE_DONE: return
            default: throw failure()
            }
        }
    }
    func load<T:Decodable>(_ type: String, since date: Date = .distantPast, limit: Int = 200000) throws -> [T] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,"SELECT body FROM history WHERE type=? AND time>=? ORDER BY time DESC,rowid DESC LIMIT ?",-1,&stmt,nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(stmt) }
        bind(type,stmt,1); sqlite3_bind_double(stmt,2,date.timeIntervalSince1970); sqlite3_bind_int64(stmt,3,Int64(limit))
        var items: [T] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                let data = Data(bytes:sqlite3_column_blob(stmt,0),count:Int(sqlite3_column_bytes(stmt,0)))
                items.append(try JSONDecoder().decode(T.self,from:data))
            case SQLITE_DONE: return items.reversed()
            default: throw failure()
            }
        }
    }
}

struct DrainWindow {
    var build: String, cpuBand: Int, displays: Int, low: Bool, rate: Double
}
struct DrainHistory {
    private var first: Sample?
    private var last: Sample?
    private var cpuSum = 0.0
    private var count = 0
    private var current: String?
    private var old: String?
    private(set) var windows: [DrainWindow] = []

    mutating func append(_ s: Sample) {
        if current != s.build { old = current; current = s.build }
        guard s.power.ac == false, let level = s.power.level, let cpu = s.cpu else {
            first = nil
            last = nil
            return
        }
        if let last, last.run != s.run || last.build != s.build || last.lowPower != s.lowPower ||
            last.displays != s.displays || s.time.timeIntervalSince(last.time) > 95 || s.time <= last.time {
            first = nil
        }
        if first == nil { first = s; cpuSum = 0; count = 0 }
        cpuSum += cpu
        count += 1
        last = s
        guard let start = first, let initial = start.power.level else { return }
        let seconds = s.time.timeIntervalSince(start.time)
        guard seconds >= 1800 else { return }
        if initial >= level {
            windows.append(.init(build:s.build,cpuBand:Int(cpuSum/Double(count)/10),displays:s.displays,
                                 low:s.lowPower,rate:Double(initial-level)*3600/seconds))
        }
        first = s
        cpuSum = cpu
        count = 1
    }
    func summary() -> String {
        guard let current else { return "Waiting for the first battery measurement." }
        guard let old else {
            return "Recording the baseline for build \(current). \(windows.count) complete half-hour windows on battery. A comparison becomes available after a macOS build change."
        }
        let groups = Dictionary(grouping:windows) { "\($0.cpuBand)-\($0.displays)-\($0.low)" }
        let matches = groups.keys.sorted().compactMap { key -> ([DrainWindow], [DrainWindow])? in
            guard let group = groups[key] else { return nil }
            let before = group.filter { $0.build == old }
            let after = group.filter { $0.build == current }
            return min(before.count, after.count) >= 3 ? (before, after) : nil
        }
        guard let (before,after) = matches.max(by:{ min($0.0.count,$0.1.count) < min($1.0.count,$1.1.count) }) else {
            return "Collecting comparable sessions for \(old) and \(current). Each build needs three half-hour windows with similar CPU load, display count and power mode."
        }
        return String(format:"Median charge loss was %.1f percentage points/hour on %@ (%d windows) and %.1f on %@ (%d windows). Display brightness and the apps in use can also affect the result.",median(before.map(\.rate)),old,before.count,median(after.map(\.rate)),current,after.count)
    }
}

func median(_ a: [Double]) -> Double {
    guard !a.isEmpty else { return 0 }
    let v = a.sorted()
    return (v[(v.count-1)/2]+v[v.count/2])/2
}

struct BatteryWearHistory {
    private var first: Sample?
    private var last: Sample?
    private var warmSeconds = 0.0, thermalSeconds = 0.0
    private var pluggedHighSeconds = 0.0, powerSeconds = 0.0
    private var firstCapacityDay: Date?, lastCapacityDay: Date?
    private var firstCapacity: [Double] = [], lastCapacity: [Double] = []

    mutating func append(_ s: Sample) {
        guard s.power.level != nil else { last = nil; return }
        if first == nil { first = s }
        if let previous = last, previous.run == s.run {
            let seconds = s.time.timeIntervalSince(previous.time)
            if seconds > 0 && seconds <= 345 {
                if let state = previous.thermalState {
                    thermalSeconds += seconds
                    if state >= ProcessInfo.ThermalState.serious.rawValue { warmSeconds += seconds }
                }
                if let ac = previous.power.ac, ac == s.power.ac, let charge = previous.power.level {
                    powerSeconds += seconds
                    if ac && charge >= 90 { pluggedHighSeconds += seconds }
                }
            }
        }
        if let health = s.power.health {
            let day = Calendar.current.startOfDay(for:s.time)
            if firstCapacityDay == nil { firstCapacityDay = day }
            if day == firstCapacityDay { firstCapacity.append(Double(health)) }
            if lastCapacityDay != day { lastCapacityDay = day; lastCapacity = [] }
            lastCapacity.append(Double(health))
        }
        last = s
    }

    func summary() -> String {
        guard let first, let last else { return "No battery measurements are available." }
        var lines = ["Recorded " + first.time.formatted(date:.abbreviated,time:.omitted) + " to " + last.time.formatted(date:.abbreviated,time:.omitted) + "."]
        if let a = firstCapacityDay, let b = lastCapacityDay, b > a {
            lines.append(String(format:"Median estimated capacity on the first and last measured days: %.1f%% → %.1f%%.",median(firstCapacity),median(lastCapacity)))
        } else {
            lines.append("Capacity trends need readings on at least two different days.")
        }
        if let a = first.power.cycles, let b = last.power.cycles {
            lines.append("Reported cycle count: \(a) → \(b).")
        }
        if powerSeconds > 0 {
            lines.append(String(format:"Plugged in at 90%% charge or higher: %.1f of %.1f observed hours.",pluggedHighSeconds/3600,powerSeconds/3600))
        }
        if thermalSeconds > 0 {
            lines.append(String(format:"Serious or critical system thermal pressure: %.1f of %.1f observed minutes.",warmSeconds/60,thermalSeconds/60))
        }
        return lines.joined(separator:"\n")
    }
}
