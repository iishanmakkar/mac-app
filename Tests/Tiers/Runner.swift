import AppKit
import SwiftUI
import CryptoKit

@main struct TierAudit {
    @MainActor static func main() async throws {
        let live = Gauge(observe:false)
        await live.measureAppEnergy()
        if Power.read().ac != nil {
            guard let result = live.liveAppEnergy else { fatalError("Live energy scan returned no result") }
            precondition(result.top.allSatisfy { $0.joules > 0 })
            print("PASS: live ten-second energy scan, matched \(result.matchedProcesses) app processes, \(result.top.count) ranked apps, AC = \(live.liveEnergyOnAC)")
        }
        let suite = "Pacekiln.Test." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let key = Curve25519.Signing.PrivateKey()
        let access = Purchases(usesAppStore:false,publicKey:key.publicKey.rawRepresentation,defaults:defaults)
        let gauge = Gauge(observe:false,purchases:access)
        let free: Set<Page> = [.overview,.batterySaver,.memorySaver,.health,.subscription]
        await access.refreshEntitlement()
        precondition(!access.hasPro)
        precondition(Set(Page.allCases.filter { $0.available(pro:access.hasPro) }) == free)
        // These calls must return before displaying panels or starting a workload.
        gauge.scan()
        gauge.export("test")
        gauge.runBenchmark()
        gauge.refreshBatteryReport()
        precondition(!gauge.busy && !gauge.benchmark)
        gauge.record("Charger","test","")
        precondition(gauge.events.isEmpty)

        func issue(_ expiry: Date?) throws -> String {
            let payload = try JSONEncoder().encode(DirectLicense(product:DirectLicense.product,id:UUID(),expiresAt:expiry))
            return payload.base64EncodedString() + "." + (try key.signature(for:payload)).base64EncodedString()
        }
        let valid = try issue(nil)
        await access.activate(valid)
        precondition(access.hasPro && Page.allCases.allSatisfy { $0.available(pro:access.hasPro) })
        let restored = Purchases(usesAppStore:false,publicKey:key.publicKey.rawRepresentation,defaults:defaults)
        await restored.refreshEntitlement()
        precondition(restored.hasPro)
        gauge.record("Charger","saved","test")
        precondition(gauge.events.count == 1)
        let missingKey = Purchases(usesAppStore:false,publicKey:nil,defaults:defaults)
        await missingKey.refreshEntitlement()
        precondition(!missingKey.hasPro)

        await access.activate(try issue(Date().addingTimeInterval(1)))
        precondition(access.hasPro)
        try await Task.sleep(for:.seconds(2))
        precondition(!access.active && !access.hasPro)
        await access.activate(valid)
        precondition(access.hasPro)
        let relief = MemoryRelief(defaults:defaults)
        var trims = 0
        relief.discardHistory = { trims += 1 }
        await relief.handlePressure()
        precondition(trims == 0)
        relief.automatic = true
        await relief.handlePressure()
        precondition(trims == 1 && relief.trimResult?.contains("footprint") == true)
        relief.automatic = false
        await relief.handlePressure()
        precondition(trims == 1)
        await relief.trim()
        precondition(trims == 2)
        print("PASS: manual trim, enabled and disabled pressure handlers, actual allocator result and measured footprint")

        let storage = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:storage) }
        let db = try History(storage)
        gauge.db = db
        gauge.page = .memorySaver
        var sample = Sampler().sample(includeProcesses:false)
        for index in 0..<400 {
            sample.time = Date().addingTimeInterval(Double(index-400)*60)
            try db.add(sample,"sample",at:sample.time)
            gauge.samples.append(sample)
        }
        await gauge.memoryRelief.trim()
        precondition(gauge.samples.count == 180)
        gauge.page = .memory
        gauge.loadProHistory()
        for _ in 0..<100 where gauge.samples.count != 400 { try await Task.sleep(for:.milliseconds(50)) }
        precondition(gauge.samples.count == 400)
        print("PASS: trim discarded 220 cached measurements and restored all 400 from disk")

        if CommandLine.arguments.count == 2 {
            let fixture = URL(fileURLWithPath:CommandLine.arguments[1]).standardizedFileURL
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            let app = try await NSWorkspace.shared.openApplication(at:fixture,configuration:config)
            defer { if !app.isTerminated { _ = app.terminate() } }
            let state = MemorySaverState()
            var entry: MemorySaverState.Entry?
            for _ in 0..<25 {
                await state.refresh()
                entry = state.apps.first { $0.pid == app.processIdentifier }
                if entry != nil { break }
                try await Task.sleep(for:.milliseconds(200))
            }
            guard let entry, entry.rss > 0, app.bundleURL?.standardizedFileURL == fixture else {
                fatalError("Disposable app missing from ranked memory list")
            }
            await state.quit(entry)
            for _ in 0..<30 where !app.isTerminated { try await Task.sleep(for:.milliseconds(200)) }
            precondition(app.isTerminated)
            await state.quit(entry)
            precondition(state.message?.contains("no longer available") == true)
            print("PASS: disposable app ranked, normal quit delivered, process exited, stale selection rejected")
        }
        print("PASS: every page in Free and Pro, restricted operations, activation, relaunch, expiry while open, renewal, missing verification key")
    }
}
