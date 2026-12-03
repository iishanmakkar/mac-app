import AppKit
import IOKit
import IOKit.ps
import Darwin
import CoreGraphics

func command(_ path: String, _ args: [String]) -> String {
    let task = Process(), pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = args
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    do { try task.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    return task.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : ""
}
func sysString(_ name: String) -> String {
    var count = 0
    guard sysctlbyname(name, nil, &count, nil, 0) == 0, count > 0 else { return "Unknown" }
    var bytes = [CChar](repeating: 0, count: count)
    guard sysctlbyname(name, &bytes, &count, nil, 0) == 0 else { return "Unknown" }
    return String(cString: bytes)
}
func number<T>(_ name: String, _ initial: T) -> T? {
    var value = initial, count = MemoryLayout<T>.size
    let status = withUnsafeMutableBytes(of: &value) { sysctlbyname(name, $0.baseAddress, &count, nil, 0) }
    return status == 0 ? value : nil
}
struct Power: Codable {
    var level: Int?, cycles: Int?, watts: Double?, adapter: Int?, health: Int?, condition: String?
    var ac: Bool?
    func monitoringInterval(threshold: Int) -> TimeInterval {
        guard ac == false, threshold > 0, let level, level <= threshold else { return 60 }
        return 300
    }
    static func read() -> Power {
        var p = Power()
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return p }
        defer { IOObjectRelease(service) }
        func prop(_ key: String) -> Any? { IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
        let now = prop("CurrentCapacity") as? Int, max = prop("MaxCapacity") as? Int
        if let now, let max, max > 0 { p.level = min(100, 100 * now / max) }
        p.ac = prop("ExternalConnected") as? Bool
        p.cycles = prop("CycleCount") as? Int
        let data = prop("BatteryData") as? [String:Any]
        if let n = (data?["NominalChargeCapacity"] as? Double ?? prop("AppleRawMaxCapacity") as? Double), let d = (data?["DesignCapacity"] as? Double ?? prop("DesignCapacity") as? Double), n > 0, d > 0 {
            p.health = Int((100 * n / d).rounded())
        }
        if let v = prop("Voltage") as? NSNumber, let a = prop("InstantAmperage") as? NSNumber {
            p.watts = v.doubleValue * Double(a.int32Value) / 1_000_000
        }
        p.adapter = (prop("AdapterDetails") as? [String:Any])?["Watts"] as? Int
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for src in sources {
                let dict = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String:Any]
                if dict?["Type"] as? String == "InternalBattery" { p.condition = dict?["BatteryHealth"] as? String }
            }
        }
        return p
    }
}
struct AppLoad: Codable { var name: String; var cpu: Double; var mb: Int }
struct Sample: Codable {
    var time = Date()
    var build: String
    var power: Power
    var cpu: Double?
    var pressure: Int?
    var swapMB: Int?
    var lowPower: Bool
    var displays: Int, apps: [AppLoad], run: String
    var appEnergy: AppEnergyWindow?
    var thermalState: Int?
}
final class Sampler: @unchecked Sendable {
    private var run = UUID().uuidString
    let build = sysString("kern.osversion")
    func startSegment() {
        run = UUID().uuidString
        previous = nil
        previousEnergy = nil
    }
    private var previous: [UInt32]?
    private var previousEnergy: EnergySnapshot?
    func sample(includeProcesses: Bool = true, trackEnergy: Bool = false) -> Sample {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_,host) }
        let result = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        var cpu: Double?
        if result == KERN_SUCCESS {
            let ticks = [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
            if let previous {
                let delta = zip(ticks, previous).map { Double($0 &- $1) }, total = delta.reduce(0,+)
                if total > 0 { cpu = 100 * (1 - delta[2] / total) }
            }
            previous = ticks
        }
        let rows: [AppLoad] = includeProcesses ? command("/bin/ps", ["-A","-o","pcpu=,rss=,ucomm="]).split(separator:"\n").compactMap { row -> AppLoad? in
            let parts = row.split(maxSplits: 2, whereSeparator: { $0.isWhitespace })
            guard parts.count == 3, let cpu = Double(parts[0]), let kb = Int(parts[1]) else { return nil }
            return AppLoad(name:String(parts[2]).trimmingCharacters(in:.whitespaces),cpu:cpu,mb:kb/1024)
        }.sorted { $0.cpu > $1.cpu } : []
        var displays: UInt32 = 0
        CGGetOnlineDisplayList(0,nil,&displays)
        let power = Power.read()
        var energy: AppEnergyWindow?
        if trackEnergy && power.ac == false {
            let snapshot = EnergySnapshot.read()
            if let previousEnergy { energy = snapshot.interval(since:previousEnergy) }
            previousEnergy = snapshot
        } else { previousEnergy = nil }
        return Sample(build:build, power:power, cpu:cpu, pressure:number("kern.memorystatus_vm_pressure_level", Int32(0)).map(Int.init),
                      swapMB:number("vm.swapusage",xsw_usage()).map { Int($0.xsu_used / 1048576) },
                      lowPower:ProcessInfo.processInfo.isLowPowerModeEnabled, displays:Int(displays), apps:Array(rows.prefix(5)), run:run,appEnergy:energy,thermalState:ProcessInfo.processInfo.thermalState.rawValue)
    }
}
struct Record: Codable, Identifiable {
    var id = UUID()
    var time = Date()
    var kind: String
    var title: String
    var detail: String
}
struct Scan: Codable {
    var time = Date()
    var root: String
    var sizes: [String:Int64]
    var errors: Int
    static func read(_ root: URL) throws -> Scan {
        let fm = FileManager.default, keys: [URLResourceKey] = [.isDirectoryKey,.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey]
        var sizes: [String:Int64] = [:], errors = 0
        let children = try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:keys)
        for child in children {
            try Task.checkCancellation()
            var size: Int64 = 0
            do {
                let v = try child.resourceValues(forKeys:Set(keys))
                if v.isDirectory == true && v.isSymbolicLink != true {
                    if let walker = fm.enumerator(at:child,includingPropertiesForKeys:keys,options:[],errorHandler:{ _,_ in errors += 1; return true }) {
                        for case let file as URL in walker {
                            try Task.checkCancellation()
                            do { let values = try file.resourceValues(forKeys:Set(keys)); if values.isRegularFile == true && values.isSymbolicLink != true { size += Int64(values.fileSize ?? 0) } }
                            catch { errors += 1 }
                        }
                    } else { errors += 1 }
                } else if v.isRegularFile == true && v.isSymbolicLink != true { size = Int64(v.fileSize ?? 0) }
            } catch { if Task.isCancelled { throw CancellationError() }; errors += 1 }
            sizes[child.lastPathComponent] = size
        }
        return Scan(root:root.standardizedFileURL.path,sizes:sizes,errors:errors)
    }
}
