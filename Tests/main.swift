import Foundation

func fixture(_ index: Int, build: String = "A", ac: Bool = false, run: String = "session") -> Sample {
    let power = Power(level: 100 - index / 5, ac: ac)
    return Sample(time: Date(timeIntervalSince1970: Double(index * 60)), build: build,
                  power: power, cpu: 12, pressure: 1, swapMB: 0, lowPower: false,
                  displays: 1, apps: [], run: run)
}

func history(_ samples: [Sample]) -> DrainHistory { samples.reduce(into:DrainHistory()) { $0.append($1) } }

let baseline = (0...90).map { fixture($0) }
let after = (91...181).map { fixture($0, build: "B") }
precondition(history(baseline).windows.count == 3)
precondition(history(baseline).windows.allSatisfy { $0.rate == 12 })
precondition(history(baseline + after).summary().contains("12.0 percentage points/hour"))
precondition(history((0...30).map { fixture($0, ac: $0 == 15) }).windows.isEmpty)
precondition(history((0...30).map { fixture($0, run: $0 < 15 ? "before" : "after") }).windows.isEmpty)
let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: directory) }
let store = try History(directory.appendingPathComponent("db"))
try store.add(baseline[1], "sample", at: baseline[1].time)
try store.add(baseline[0], "sample", at: baseline[0].time)
let reloaded: [Sample] = try store.load("sample")
precondition(reloaded.map(\.time) == baseline.prefix(2).map(\.time))
let reports = try History(directory.appendingPathComponent("reports"))
for sample in baseline + after { try reports.add(sample,"sample",at:sample.time) }
let streamed = try reports.batteryReport(since:.distantPast)
precondition(streamed == history(baseline + after).summary())
let folder = directory.appendingPathComponent("data")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let file = folder.appendingPathComponent("test.txt")
try Data(repeating: 0, count: 10).write(to: file)
let beforeScan = try Scan.read(folder)
try Data(repeating: 0, count: 40).write(to: file)
let afterScan = try Scan.read(folder)
precondition(afterScan.sizes["test.txt"] == beforeScan.sizes["test.txt"]! + 30)
try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("alias"), withDestinationURL: file)
let linkedScan = try Scan.read(folder)
precondition(linkedScan.sizes["alias"] == 0)
let note = Record(kind: "Sleep", title: "Wake", detail: "")
try store.add(note, "event", at: Date(timeIntervalSince1970: 0))
try store.pruneSamples(now: Date(timeIntervalSince1970: 91 * 86400))
let remainingSamples: [Sample] = try store.load("sample")
let remainingEvents: [Record] = try store.load("event")
precondition(remainingSamples.isEmpty && remainingEvents.count == 1)
print("PASS: session matching, AC and wake boundaries, saved sample ordering, retention, disk deltas, and symbolic links")

precondition(Power(level:20,ac:false).monitoringInterval(threshold:20) == 300)
precondition(Power(level:21,ac:false).monitoringInterval(threshold:20) == 60)
precondition(Power(level:10,ac:true).monitoringInterval(threshold:20) == 60)
precondition(Power(level:10,ac:false).monitoringInterval(threshold:0) == 60)
precondition(Power().monitoringInterval(threshold:20) == 60)
print("PASS: Battery Saver schedules five-minute sampling only when enabled and on low battery")

let t = Date()
let base = EnergySnapshot(date:t, processes:[
    1:.init(started:10,bundle:"/A.app",nanojoules:100),
    2:.init(started:20,bundle:"/A.app",nanojoules:100),
    3:.init(started:30,bundle:"/B.app",nanojoules:200),
    4:.init(started:40,bundle:"/C.app",nanojoules:500)
])
let nextEnergy = EnergySnapshot(date:t.addingTimeInterval(60),processes:[
    1:.init(started:10,bundle:"/A.app",nanojoules:1_000_000_100),
    2:.init(started:20,bundle:"/A.app",nanojoules:2_000_000_100),
    3:.init(started:31,bundle:"/B.app",nanojoules:99_000_000_000),
    4:.init(started:40,bundle:"/C.app",nanojoules:4)
])
let interval = nextEnergy.interval(since:base)!
precondition(interval.top.count == 1 && interval.top[0].name == "A" && interval.top[0].joules == 3 && interval.matchedProcesses == 2)
precondition(EnergySnapshot(date:t.addingTimeInterval(3600),processes:[:]).interval(since:base) == nil)
let noEnergy = EnergySnapshot(date:t.addingTimeInterval(60),processes:[:]).interval(since:base)!
precondition(!noEnergy.countersAvailable && noEnergy.top.isEmpty)
var wear = BatteryWearHistory()
var earlier = fixture(0,ac:true)
earlier.time = Date(timeIntervalSince1970:1_000_000)
earlier.power.health = 96
earlier.power.cycles = 90
earlier.thermalState = ProcessInfo.ThermalState.serious.rawValue
wear.append(earlier)
earlier.time.addTimeInterval(60)
wear.append(earlier)
earlier.time.addTimeInterval(86400)
earlier.power.health = 94
earlier.power.cycles = 91
wear.append(earlier)
let wearText = wear.summary()
precondition(wearText.contains("96.0% → 94.0%") && wearText.contains("90 → 91") && wearText.contains("1.0 of 1.0 observed minutes"))
print("PASS: app grouping, energy units, PID reuse, reset counters, missing data, sleep gaps, capacity trends, cycles and thermal coverage")
