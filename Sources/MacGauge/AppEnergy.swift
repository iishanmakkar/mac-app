import Foundation
import Darwin

struct AppEnergyReading: Codable {
    var name: String
    var joules: Double
}

struct AppEnergyWindow: Codable {
    var start: Date
    var end: Date
    var top: [AppEnergyReading]
    var matchedProcesses: Int
    var countersAvailable: Bool
}

struct EnergyCounter {
    var started: UInt64
    var bundle: String
    var nanojoules: UInt64
}

struct EnergySnapshot {
    var date: Date
    var processes: [pid_t:EnergyCounter]

    static func read() -> Self {
        var processes: [pid_t:EnergyCounter] = [:]
        let count = Int(proc_listallpids(nil,0))
        var pids = [pid_t](repeating:0,count:max(256,count + 128))
        let n = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress,Int32($0.count)) }
        var path = [CChar](repeating:0,count:4 * Int(MAXPATHLEN))
        for pid in pids.prefix(max(0,Int(n))) where pid > 0 {
            guard proc_pidpath(pid,&path,UInt32(path.count)) > 0 else { continue }
            let fullPath = String(cString:path)
            guard let end = fullPath.range(of:".app/Contents/",options:.caseInsensitive) else { continue }
            let bundle = String(fullPath[..<end.lowerBound]) + ".app"
            var usage = rusage_info_v6()
            let result = withUnsafeMutablePointer(to:&usage) {
                $0.withMemoryRebound(to:rusage_info_t?.self,capacity:1) { proc_pid_rusage(pid,RUSAGE_INFO_V6,$0) }
            }
            if result == 0 {
                processes[pid] = EnergyCounter(started:usage.ri_proc_start_abstime,bundle:bundle,nanojoules:usage.ri_energy_nj)
            }
        }
        return Self(date:Date(),processes:processes)
    }

    func interval(since previous: Self) -> AppEnergyWindow? {
        let duration = date.timeIntervalSince(previous.date)
        guard duration >= 1, duration <= 345 else { return nil }
        var totals: [String:Double] = [:]
        var matched = 0, available = false
        for (pid, now) in processes {
            guard let old = previous.processes[pid], old.started == now.started, old.bundle == now.bundle,
                  now.nanojoules >= old.nanojoules else { continue }
            matched += 1
            if now.nanojoules > 0 { available = true }
            if now.nanojoules > old.nanojoules {
                totals[now.bundle,default:0] += Double(now.nanojoules-old.nanojoules)/1e9
            }
        }
        let rows = totals.sorted { a,b in a.value == b.value ? a.key < b.key : a.value > b.value }
        return AppEnergyWindow(start:previous.date,end:date,top:rows.prefix(5).map {
            AppEnergyReading(name:URL(fileURLWithPath:$0.key).deletingPathExtension().lastPathComponent,joules:$0.value)
        },matchedProcesses:matched,countersAvailable:available)
    }
}
