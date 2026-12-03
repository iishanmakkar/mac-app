import Foundation
import Darwin

func require(_ result: Bool, _ description: String) throws {
    guard result else { throw StorageFailure(reason: description) }
}

func stress() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let storeURL = root.appendingPathComponent("history")
    let store = try History(storeURL)
    let samplesPerWorker = 5_000
    let start = Date().addingTimeInterval(-30 * 86400)
    let workers = 4
    let failures = DispatchQueue(label:"test failures")
    var errors: [String] = []
    DispatchQueue.concurrentPerform(iterations:workers) { worker in
        do {
            for index in 0..<samplesPerWorker {
                let t = start.addingTimeInterval(Double(index * workers + worker) * 60)
                let sample = Sample(time:t,build:"stress",power:Power(level:70,ac:false),cpu:10,
                                    pressure:1,swapMB:0,lowPower:false,displays:1,apps:[],run:"stress")
                try store.add(sample,"sample",at:t)
            }
        } catch { failures.sync { errors.append(error.localizedDescription) } }
    }
    try require(errors.isEmpty,"Concurrent SQLite writes reported an error")
    let reopened = try History(storeURL)
    let saved: [Sample] = try reopened.load("sample")
    try require(saved.count == workers * samplesPerWorker,"Concurrent writes lost records")
    try require(zip(saved,saved.dropFirst()).allSatisfy { $0.time < $1.time },"Reload returned incorrect ordering")
    try require(saved.reduce(into:DrainHistory()) { $0.append($1) }.windows.count == (saved.count - 1) / 30,"Charge window count changed under load")
    let report = try reopened.batteryReport(since:.distantPast)
    try require(report.contains("Recording the baseline"),"Single-build history claimed to compare builds")
    print("PASS: 20,000 samples across four concurrent writers, reopened in chronological order")

    let folder = root.appendingPathComponent("scan")
    let groups = 40, filesPerGroup = 250
    for group in 0..<groups {
        let dir = folder.appendingPathComponent("group-\(group)")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        for file in 0..<filesPerGroup {
            try Data(repeating:0,count:file + 1).write(to:dir.appendingPathComponent("\(file)"))
        }
    }
    let before = try Scan.read(folder)
    try require(before.errors == 0 && before.sizes.count == groups,"Full scan reported errors")
    try require(before.sizes.values.allSatisfy { $0 == Int64(filesPerGroup * (filesPerGroup + 1) / 2) },"File sizes did not sum correctly")
    try Data(repeating:1,count:1_001).write(to:folder.appendingPathComponent("group-3/0"))
    try FileManager.default.removeItem(at:folder.appendingPathComponent("group-4/249"))
    let after = try Scan.read(folder)
    try require(after.sizes["group-3"] == before.sizes["group-3"]! + 1_000,"Growth delta incorrect")
    try require(after.sizes["group-4"] == before.sizes["group-4"]! - 250,"Deletion delta incorrect")
    print("PASS: 10,000 real files across two scans with exact growth and deletion deltas")

    let sampler = Sampler()
    var prior = sampler.sample(includeProcesses:false)
    var validCPU = 0
    for _ in 0..<40 {
        Thread.sleep(forTimeInterval:0.25)
        let next = sampler.sample(includeProcesses:false)
        try require(next.apps.isEmpty,"Background sampling enumerated processes")
        if let cpu = next.cpu {
            try require((0...100).contains(cpu),"CPU reading was out of range")
            validCPU += 1
        }
        try require(next.time >= prior.time,"Sample timestamp reversed")
        prior = next
    }
    try require(validCPU >= 30,"Host CPU counters rarely advanced between samples")
    let details = sampler.sample()
    try require(!details.apps.isEmpty && details.apps.count <= 5,"Foreground process list was invalid")
    print("PASS: 40 live telemetry samples and foreground-only process enumeration")
    let bytes = malloc_zone_pressure_relief(nil,0)
    print("PASS: real allocator trim returned \(bytes) released bytes for this test process")
}
do { try stress() } catch {
    FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
    exit(1)
}
