import SwiftUI
import Combine
import Charts
import CryptoKit
import IOKit.ps
import ServiceManagement

@MainActor final class Gauge: ObservableObject {
    let memoryRelief = MemoryRelief()
    let purchases: Purchases
    @Published var samples: [Sample] = []
    @Published var events: [Record] = []
    @Published var scans: [Scan] = []
    @Published var notice = ""
    @Published var busy = false
    @Published var benchmark = false
    @Published var page: Page? = .overview
    @Published var selectedSample: Date?
    @Published var checked: Set<String> = []
    @Published var inspectionMode = "Checklist"
    @Published private(set) var batteryReport = "Loading battery history…"
    private var reportRefresh = Date.distantPast
    private var reportLoading = false
    @Published private(set) var wearReport: String?
    @Published private(set) var readingWear = false
    @Published private(set) var loginStatus = SMAppService.mainApp.status
    let sampler = Sampler(), work = DispatchQueue(label:"telemetry",qos:.utility)
    var db: History?, usb: USBObserver?, timer: Timer?, sleep: (Date,Int?)?
    var tokens: [NSObjectProtocol] = []
    private var accessObserver: AnyCancellable?
    private var historyGeneration = UUID()
    private var loadedProHistory = false
    private var powerSource: CFRunLoopSource?
    private var lastExternalPower: Bool?
    @Published private(set) var savingBattery = false
    private let writes = DispatchQueue(label:"history writes",qos:.utility)
    private var lastPrune = Date()
    private var collecting = false
    @Published var batterySaverThreshold = UserDefaults.standard.object(forKey:"batterySaverThreshold") as? Int ?? 0 {
        didSet {
            UserDefaults.standard.set(batterySaverThreshold,forKey:"batterySaverThreshold")
            if timer != nil { updatePowerSchedule() }
        }
    }
    @Published var trackAppEnergy = UserDefaults.standard.bool(forKey:"trackAppEnergy") {
        didSet {
            UserDefaults.standard.set(trackAppEnergy,forKey:"trackAppEnergy")
            collect(newSegment:true)
        }
    }
    @Published private(set) var measuringAppEnergy = false
    @Published private(set) var energyNotice: String?
    @Published private(set) var liveAppEnergy: AppEnergyWindow?
    private(set) var liveEnergyOnAC = false
    private var powerSegment = UUID()

    func measureAppEnergy() async {
        guard !measuringAppEnergy else { return }
        let segment = powerSegment
        let startPower = Power.read().ac
        guard let startPower else { energyNotice = "The battery power source is unavailable."; return }
        measuringAppEnergy = true
        energyNotice = nil
        defer { measuringAppEnergy = false }
        let initial = await Task.detached(priority:.utility) { EnergySnapshot.read() }.value
        do { try await Task.sleep(for:.seconds(10)) } catch { return }
        let end = await Task.detached(priority:.utility) { EnergySnapshot.read() }.value
        guard segment == powerSegment, Power.read().ac == startPower,
              end.date.timeIntervalSince(initial.date) < 15, let window = end.interval(since:initial) else {
            energyNotice = "The measurement was interrupted. Run it again with the same power source."
            return
        }
        liveEnergyOnAC = startPower
        liveAppEnergy = window
    }
    var latest: Sample? { samples.last }
    init(observe: Bool = true, purchases: Purchases? = nil) {
        self.purchases = purchases ?? Purchases()
        memoryRelief.discardHistory = { [weak self] in self?.discardInactiveHistory() }
        guard observe else { return }
        self.purchases.start()
        do {
            let root = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
            let store = try History(root.appendingPathComponent("Mac Gauge"))
            db = store
            samples = try store.load("sample",since:Date().addingTimeInterval(-7*86400),limit:180)
        } catch { notice = error.localizedDescription }
        accessObserver = self.purchases.$active.removeDuplicates().sink { [weak self] active in
            guard let self else { return }
            if active {
                self.usb = USBObserver { [weak self] title, detail in self?.record("Hardware",title,detail) }
                if self.page?.requiresPro == true { Task { @MainActor in self.loadProHistory() } }
            } else {
                self.usb = nil
                self.events = []
                self.scans = []
                self.samples = Array(self.samples.suffix(180))
                self.historyGeneration = UUID()
                self.loadedProHistory = false
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        for (name,title) in [(NSWorkspace.didMountNotification,"Volume mounted"),(NSWorkspace.didUnmountNotification,"Volume unmounted")] {
            tokens.append(center.addObserver(forName:name,object:nil,queue:.main) { [weak self] note in
                let volume = (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.lastPathComponent ?? "Volume"
                MainActor.assumeIsolated { self?.record("Hardware",title,volume) }
            })
        }
        tokens.append(center.addObserver(forName:NSWorkspace.willSleepNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sleep = (Date(),Power.read().level)
                self?.record("Sleep","Mac went to sleep","")
            }
        })
        tokens.append(center.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                var detail = ""
                if let (start, before) = self.sleep {
                    detail = "Slept for \(Int(Date().timeIntervalSince(start)/60)) min."
                    if let before, let after = Power.read().level { detail += " Battery \(before)% → \(after)%." }
                }
                self.sleep = nil
                self.record("Sleep","Mac woke",detail)
                self.collect(newSegment: true)
            }
        })
        collect()
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<Gauge>.fromOpaque(context).takeUnretainedValue().updatePowerSchedule()
            }
        },context)?.takeRetainedValue() {
            powerSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(),source,.commonModes)
        }
        updatePowerSchedule()
        if Bundle.main.bundleURL.pathExtension == "app",
           !UserDefaults.standard.bool(forKey:"didRequestLaunchAtLogin") {
            UserDefaults.standard.set(true,forKey:"didRequestLaunchAtLogin")
            if loginStatus == .notRegistered { setLaunchAtLogin(true) }
        }
    }
    private func discardInactiveHistory() {
        // Only remove data when a persisted copy can be read back on navigation.
        guard db != nil, page?.requiresPro != true else { return }
        historyGeneration = UUID()
        loadedProHistory = false
        samples = Array(samples.suffix(180))
        events = []
        scans = []
    }
    func loadProHistory() {
        guard purchases.hasPro, let db, !loadedProHistory else { return }
        loadedProHistory = true
        let generation = historyGeneration
        writes.async { [weak self] in
            do {
                var saved: [Sample] = try db.load("sample",since:Date().addingTimeInterval(-7*86400))
                for i in saved.indices.dropLast(180) { saved[i].apps = [] }
                let records: [Record] = try db.load("event")
                let folders: [Scan] = try db.load("scan")
                let restored = saved
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.purchases.hasPro, self.historyGeneration == generation else { return }
                    // Include measurements and events received while SQLite was reading.
                    let dates = Set(restored.map(\.time)), ids = Set(records.map(\.id))
                    let scanDates = Set(folders.map(\.time))
                    self.samples = (restored + self.samples.filter { !dates.contains($0.time) }).sorted { $0.time < $1.time }
                    self.events = records + self.events.filter { !ids.contains($0.id) }
                    self.scans = folders + self.scans.filter { !scanDates.contains($0.time) }
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard self?.historyGeneration == generation else { return }
                    self?.loadedProHistory = false
                    self?.notice = error.localizedDescription
                }
            }
        }
    }
    func refreshLoginStatus() {
        loginStatus = SMAppService.mainApp.status
    }
    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { notice = error.localizedDescription }
        refreshLoginStatus()
    }
    deinit {
        timer?.invalidate()
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        for token in tokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }
    private func updatePowerSchedule() {
        let power = Power.read()
        if let previous = lastExternalPower, let current = power.ac, previous != current {
            collect(newSegment: true)
        }
        lastExternalPower = power.ac
        let interval = power.monitoringInterval(threshold:batterySaverThreshold)
        if savingBattery != (interval == 300) { savingBattery = interval == 300 }
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        let next = Timer(fire:Date().addingTimeInterval(interval),interval:interval,repeats:true) { [weak self] _ in
            MainActor.assumeIsolated { self?.collect() }
        }
        next.tolerance = interval * 0.1
        RunLoop.main.add(next,forMode:.common)
        timer = next
    }
    func persist<T:Encodable>(_ value:T,_ type:String,_ time:Date) {
        guard let db else { return }
        writes.async { [weak self] in
            do { try db.add(value,type,at:time) }
            catch { DispatchQueue.main.async { [weak self] in self?.notice = error.localizedDescription } }
        }
    }
    func record(_ kind:String,_ title:String,_ detail:String) {
        guard purchases.hasPro else { return }
        let event = Record(kind:kind,title:title,detail:detail)
        events.append(event)
        persist(event,"event",event.time)
    }
    func collect(newSegment: Bool = false) {
        guard newSegment || (!collecting && !benchmark) else { return }
        if newSegment { powerSegment = UUID() }
        collecting = true
        let sampler = sampler
        let includeProcesses = page == .performance && purchases.hasPro && NSApp.isActive
        let trackEnergy = trackAppEnergy
        work.async { [weak self] in
            if newSegment { sampler.startSegment() }
            let value = sampler.sample(includeProcesses:includeProcesses,trackEnergy:trackEnergy)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.collecting = false
                self.samples.append(value)
                if self.samples.count > 180 {
                    if self.loadedProHistory { self.samples[self.samples.count - 181].apps = [] }
                    else { self.samples.removeFirst(self.samples.count - 180) }
                }
                self.persist(value,"sample",value.time)
                if self.page == .updates && NSApp.isActive { self.refreshBatteryReport() }
                if value.time.timeIntervalSince(self.lastPrune) >= 86400 {
                    self.lastPrune = value.time
                    self.samples.removeAll { $0.time < value.time.addingTimeInterval(-7 * 86400) }
                    let db = self.db
                    self.writes.async { [weak self] in
                        do { try db?.pruneSamples(now:value.time) }
                        catch { DispatchQueue.main.async { [weak self] in self?.notice = error.localizedDescription } }
                    }
                }
            }
        }
    }
    func refreshBatteryReport(force: Bool = false) {
        guard purchases.hasPro, !reportLoading, force || Date().timeIntervalSince(reportRefresh) >= 300 else { return }
        guard let db else {
            batteryReport = "Saved battery history is unavailable."
            return
        }
        reportLoading = true
        reportRefresh = Date()
        writes.async { [weak self] in
            let report: String
            do {
                report = try db.batteryReport(since:Date().addingTimeInterval(-90 * 86400))
            } catch {
                report = "Could not read battery history. \(error.localizedDescription)"
            }
            DispatchQueue.main.async { [weak self] in
                self?.batteryReport = report
                self?.reportLoading = false
            }
        }
    }
    func refreshWearReport() {
        guard !readingWear else { return }
        guard let db else { wearReport = "Saved battery history is unavailable."; return }
        readingWear = true
        work.async { [weak self] in
            let result: String
            do { result = try db.wearReport(since:Date().addingTimeInterval(-30*86400)) }
            catch { result = "Could not read battery history. " + error.localizedDescription }
            DispatchQueue.main.async { [weak self] in
                self?.wearReport = result
                self?.readingWear = false
            }
        }
    }
    func scan() {
        guard purchases.hasPro, !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, purchases.hasPro, let url = panel.url else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached(priority:.utility) { try Scan.read(url) }.value
                scans.append(result)
                persist(result,"scan",result.time)
            } catch { notice = error.localizedDescription }
        }
    }
    func export(_ report:String) {
        guard purchases.hasPro else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Pacekiln Report.txt"
        guard panel.runModal() == .OK, purchases.hasPro, let url = panel.url else { return }
        do { try report.write(to:url,atomically:true,encoding:.utf8) } catch { notice = error.localizedDescription }
    }
    func runBenchmark() {
        guard purchases.hasPro, !benchmark, Power.read().ac == false else { return }
        benchmark = true
        collect(newSegment: true)
        Task {
            let result = await Task.detached(priority:.utility) { () -> String in
                let clock = ContinuousClock()
                let start = clock.now
                let initial = Power.read()
                var power = initial
                var last = start
                var energy = 0.0
                var covered = 0.0
                var block = Data(repeating:71,count:1_048_576)
                var count = 0
                while clock.now - start < .seconds(60) {
                    for _ in 0..<32 {
                        let digest = SHA256.hash(data:block)
                        block[0] = digest.first(where: { _ in true }) ?? 0
                        count += 1
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                    let now = clock.now
                    let next = Power.read()
                    let elapsed = (now - last).components
                    let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                    guard next.ac == false, seconds < 3 else { return "Test interrupted by a power change or sampling gap." }
                    if let before = power.watts, let after = next.watts, before <= 0, after <= 0 {
                        energy += -(before + after) / 2 * seconds
                        covered += seconds
                    }
                    power = next
                    last = now
                }
                let measured = covered >= 54
                    ? String(format:"%.2f W mean battery draw over %.0f s",energy / covered,covered)
                    : "Insufficient battery power samples"
                return "\(initial.level.map { "\($0)%" } ?? "—") → \(power.level.map { "\($0)%" } ?? "—") · \(measured) · \(count) MiB hashed · build \(sysString("kern.osversion"))."
            }.value
            record("Benchmark","Battery workload test",result)
            benchmark = false
            collect(newSegment: true)
        }
    }
}

enum Page: String, CaseIterable, Identifiable {
    case batterySaver = "Battery Saver", memorySaver = "Memory Saver", subscription = "Pacekiln Pro"
    case overview = "Overview", updates = "Battery & Updates", memory = "Memory Advisor", inspection = "Used Mac Inspection", disk = "Disk Growth", performance = "Performance History", sleep = "Overnight Drain", charger = "Charger Comparison", hardware = "Drive Disconnects", health = "Battery Health", benchmark = "Battery Benchmark"
    var id: String { rawValue }
    var requiresPro: Bool {
        switch self {
        case .overview, .health, .batterySaver, .memorySaver, .subscription: return false
        case .updates, .memory, .inspection, .disk, .performance, .sleep, .charger, .hardware, .benchmark: return true
        }
    }
    func available(pro: Bool) -> Bool { pro || !requiresPro }
    var icon: String {
        switch self {
        case .batterySaver: "battery.25percent"
        case .memorySaver: "memorychip"
        case .subscription: "star.circle"
        case .overview: "gauge.with.dots.needle.50percent"
        case .updates: "arrow.trianglehead.clockwise"
        case .memory: "memorychip"
        case .inspection: "checklist"
        case .disk: "internaldrive"
        case .performance: "waveform.path"
        case .sleep: "moon.stars"
        case .charger: "powerplug"
        case .hardware: "externaldrive"
        case .health: "battery.75percent"
        case .benchmark: "timer"
        }
    }
}

private final class LicenseInput: ObservableObject { @Published var code = "" }

struct Dashboard: View {
    @ObservedObject var gauge: Gauge
    @ObservedObject var purchases: Purchases
    @StateObject private var licenseInput = LicenseInput()

    init(gauge: Gauge) {
        self.gauge = gauge
        self.purchases = gauge.purchases
    }
    let checks = ["Display and dead pixels","Keyboard and trackpad","Camera and microphone","Speakers","Charging and ports","Activation Lock verified with seller","Management enrollment checked with seller"]
    var current: Sample? { gauge.latest }
    var power: Power { current?.power ?? Power() }
    func value(_ n:Int?,_ unit:String = "") -> String { n.map { "\($0)\(unit)" } ?? "—" }
    func watts(_ n:Double?) -> String { n.map { String(format:"%+.1f W",$0) } ?? "—" }
    func pressure(_ n:Int?) -> String {
        switch n { case 1: "Normal"; case 2: "Warning"; case 4: "Critical"; default: "—" }
    }
    var body: some View {
        NavigationSplitView {
            List(selection:$gauge.page) {
                Section("Pacekiln") {
                    Label(Page.overview.rawValue,systemImage:Page.overview.icon).tag(Page.overview)
                }
                Section("Diagnostics") {
                    ForEach(Page.allCases.filter { $0 != .overview }) { item in HStack { Label(item.rawValue,systemImage:item.icon); Spacer(); if !item.available(pro:purchases.hasPro) { Image(systemName:"lock").foregroundStyle(.secondary).accessibilityLabel("Pro feature") } }.tag(item) }
                }
            }.listStyle(.sidebar).navigationSplitViewColumnWidth(min:195,ideal:220,max:280)
            .safeAreaInset(edge:.bottom) {
                Label("Local storage",systemImage:"lock.shield").foregroundStyle(.secondary)
                    .font(.caption).frame(maxWidth:.infinity,alignment:.leading).padding(16)
            }
        } detail: {
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    header(gauge.page ?? .overview)
                    let selected = gauge.page ?? .overview
                    if selected.available(pro:purchases.hasPro) {
                        content(selected)
                    } else {
                        card("Included with Pacekiln Pro") {
                            Text("Unlock \(selected.rawValue) and all advanced diagnostics.")
                            Button("View Pacekiln Pro") { gauge.page = .subscription }.buttonStyle(.borderedProminent)
                        }
                    }
                }.frame(maxWidth:950,alignment:.leading).padding(30).frame(maxWidth:.infinity)
            }.background(Color(nsColor:.windowBackgroundColor))
             .onChange(of:gauge.page) { _, page in
                 gauge.selectedSample = nil
                 if page?.requiresPro == true { gauge.loadProHistory() }
                 if page == .performance && purchases.hasPro { gauge.collect() }
                 if page == .updates { gauge.refreshBatteryReport(force:true) }
                 if page == .subscription && purchases.usesAppStore { Task { await purchases.loadProduct() } }
             }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            gauge.refreshLoginStatus()
            Task { await purchases.refreshEntitlement() }
        }
        .onChange(of:purchases.active) { _, active in
            if active && gauge.page == .updates { gauge.refreshBatteryReport(force:true) }
        }
        .toolbar {
            Button { gauge.collect() } label: { Label("Refresh",systemImage:"arrow.clockwise") }
        }
        .alert("Pacekiln",isPresented:Binding(get:{ !gauge.notice.isEmpty },set:{ if !$0 { gauge.notice = "" } })) {
            Button("OK") { gauge.notice = "" }
        } message: { Text(gauge.notice) }
    }
    func header(_ page:Page) -> some View {
        HStack(spacing:16) {
            Image(systemName:page.icon).font(.system(size:29,weight:.medium)).foregroundStyle(.white)
                .frame(width:60,height:60).background(.blue.gradient,in:RoundedRectangle(cornerRadius:17))
            VStack(alignment:.leading,spacing:4) {
                Text(page == .overview ? "Pacekiln" : page.rawValue).font(.system(size:34,weight:.bold))
                Text(page == .overview ? "\(sysString("hw.model")) · macOS build \(current?.build ?? sysString("kern.osversion"))" : (current.map { "Updated \($0.time.formatted(date:.omitted,time:.shortened))" } ?? "Waiting for measurements"))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }.padding(.bottom,6)
    }
    func card<V:View>(_ title:String,@ViewBuilder _ inner:()->V) -> some View {
        VStack(alignment:.leading,spacing:12) {
            Text(title).font(.headline)
            inner()
        }.padding(18).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:17))
            .overlay(RoundedRectangle(cornerRadius:17).strokeBorder(.primary.opacity(0.07)))
    }
    func metric(_ title:String,_ text:String,_ icon:String) -> some View {
        card(title) {
            Image(systemName:icon).foregroundStyle(.blue).accessibilityHidden(true)
            Text(text).font(.system(size:25,weight:.semibold,design:.rounded)).monospacedDigit()
        }
    }
    func plot(_ title:String,_ tint:Color,_ data:[Sample],_ metric:@escaping (Sample)->Double?) -> some View {
        let count = data.lazy.compactMap(metric).prefix(2).count
        return card(title) {
            if count < 2 {
                Text(count == 0 ? "Waiting for the first measurement." : "The chart appears after the next measurement.")
                    .foregroundStyle(.secondary).padding(.vertical,14)
            } else {
                Chart {
                    ForEach(Array(data.enumerated()),id:\.offset) { item in
                        if let y = metric(item.element) {
                            LineMark(x:.value("Time",item.element.time),y:.value(title,y)).foregroundStyle(tint)
                            if data.count < 12 { PointMark(x:.value("Time",item.element.time),y:.value(title,y)).foregroundStyle(tint) }
                        }
                    }
                }.frame(height:165).chartXSelection(value:$gauge.selectedSample)
            }
        }
    }
    func timeline(_ kinds:Set<String>, empty:String) -> some View {
        let rows = gauge.events.filter { kinds.contains($0.kind) }.suffix(60).reversed()
        return card("Recorded events") {
            if rows.isEmpty { Text(empty).foregroundStyle(.secondary) }
            ForEach(Array(rows)) { event in
                HStack(alignment:.top) {
                    VStack(alignment:.leading,spacing:3) {
                        Text(event.title).fontWeight(.medium)
                        if !event.detail.isEmpty { Text(event.detail).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Text(event.time.formatted(date:.abbreviated,time:.shortened)).foregroundStyle(.secondary)
                }.padding(.vertical,4)
            }
        }
    }
    @ViewBuilder func content(_ page:Page) -> some View {
        let recent = Array(gauge.samples.suffix(180))
        switch page {
        case .subscription:
            card("Pacekiln Pro") {
                Text("Unlock all nine advanced diagnostics, including battery comparisons, performance history, disk growth, and inspection reports.")
                if purchases.active {
                    Label(purchases.usesAppStore ? "Subscription active" : "License active",systemImage:"checkmark.circle").foregroundStyle(.green)
                } else if !purchases.usesAppStore {
                    if purchases.canActivateDirect {
                        TextField("License code",text:$licenseInput.code)
                        Button("Activate License") {
                            Task {
                                await purchases.activate(licenseInput.code)
                                if purchases.active { licenseInput.code = "" }
                            }
                        }.disabled(licenseInput.code.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    } else {
                        Text("This build is available for local evaluation.").foregroundStyle(.secondary)
                    }
                } else if let product = purchases.product {
                    Text("\(product.displayPrice) per month. Automatically renews until canceled.")
                    Button("Subscribe") { Task { await purchases.purchase() } }.buttonStyle(.borderedProminent)
                        .disabled(purchases.loading)
                } else {
                    Button("Check Availability") { Task { await purchases.loadProduct() } }.disabled(purchases.loading)
                }
                if purchases.usesAppStore {
                    Button("Restore Purchases") { Task { await purchases.restore() } }.disabled(purchases.loading)
                }
                if purchases.loading { ProgressView().controlSize(.small) }
                if let message = purchases.message { Text(message).foregroundStyle(.secondary) }
            }
        case .batterySaver:
            HStack {
                metric("Battery",value(power.level,"%"),"battery.75percent")
                metric("Mac Low Power Mode",current.map { $0.lowPower ? "On" : "Off" } ?? "—","bolt")
            }
            card("Pacekiln battery saver") {
                Picker("Reduce monitoring on battery at",selection:$gauge.batterySaverThreshold) {
                    Text("Off").tag(0)
                    ForEach([15,20,30,50],id:\.self) { Text("\($0)%").tag($0) }
                }
                Text(gauge.savingBattery ? "Active · Sampling every five minutes." : "Standard monitoring · Sampling every minute.")
                Text("Reduced monitoring leaves gaps in minute-by-minute reports.").foregroundStyle(.secondary)
            }
            card("Apps using the most processor energy") {
                Toggle("Measure apps while on battery",isOn:$gauge.trackAppEnergy)
                Button(gauge.measuringAppEnergy ? "Measuring for 10 seconds…" : "Measure Apps Now") {
                    Task { await gauge.measureAppEnergy() }
                }.disabled(gauge.measuringAppEnergy)
                if let notice = gauge.energyNotice { Text(notice) }
                let automatic = gauge.samples.reversed().lazy.compactMap { $0.appEnergy }.first
                let useLive = gauge.liveAppEnergy.map { $0.end > (automatic?.end ?? .distantPast) } ?? false
                if let window = useLive ? gauge.liveAppEnergy : automatic {
                    Text("\(window.start.formatted(date:.abbreviated,time:.shortened)) · \(Int(window.end.timeIntervalSince(window.start).rounded())) seconds · \(useLive && gauge.liveEnergyOnAC ? "plugged-in measurement" : "on battery")")
                    if !window.countersAvailable {
                        Text("Per-app energy counters were unavailable in this interval.")
                    } else if window.top.isEmpty {
                        Text("No measurable increase in tracked app energy during this interval.")
                    } else {
                        ForEach(Array(window.top.enumerated()),id:\.offset) { row in
                            LabeledContent(row.element.name,value:String(format:"%.3f J",row.element.joules))
                        }
                    }
                    Text("\(window.matchedProcesses) readable app processes matched across both readings.")
                } else {
                    Text(gauge.trackAppEnergy ? "Waiting for two readings on battery." : "Turn on measurement to identify the largest app contributors during an unplugged interval.")
                }
                Text("Ranks processor energy in joules, including identifiable bundled helpers. Display, GPU, network, and inaccessible processes can also consume battery power.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            card("macOS energy mode") {
                Text("Choose Low Power Mode in System Settings to reduce system energy use.").foregroundStyle(.secondary)
                Button("Open Battery Settings") {
                    if let url = URL(string:"x-apple.systempreferences:com.apple.preference.battery") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        case .memorySaver:
            MemorySaverView(relief:gauge.memoryRelief)
        case .overview:
            HStack {
                metric("Battery",value(power.level,"%"),"battery.75percent")
                metric("CPU",value(current?.cpu.map(Int.init),"%"),"cpu")
                metric("Memory pressure",pressure(current?.pressure),"memorychip")
            }
            plot("Battery level (%)",.green,recent) { $0.power.level.map(Double.init) }
            card("Startup") {
                Toggle("Open at login",isOn:Binding(
                    get:{ gauge.loginStatus == .enabled || gauge.loginStatus == .requiresApproval },
                    set:{ gauge.setLaunchAtLogin($0) }
                ))
                if gauge.loginStatus == .requiresApproval {
                    Button("Review in Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            card("Diagnostics") {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:210),alignment:.leading)],alignment:.leading,spacing:10) {
                    ForEach(Page.allCases.filter { $0 != .overview }) { item in
                        Button { gauge.page = item } label: {
                            Label(item.rawValue,systemImage:item.icon).frame(maxWidth:.infinity,alignment:.leading).padding(6)
                        }.buttonStyle(.bordered)
                    }
                }
            }
        case .updates:
            card("Compare macOS builds") {
                Text(power.level == nil ? "Battery telemetry is unavailable on this Mac." : gauge.batteryReport)
                if purchases.hasPro, let current, let charge = current.power.level {
                    Button("Export Battery Report…") {
                        gauge.export("Pacekiln Battery Report\n\(Date().formatted())\nmacOS build \(current.build) · charge \(charge)%\n\n\(gauge.batteryReport)")
                    }
                } else if power.level != nil {
                    Button("Report Export in Pro") { gauge.page = .subscription }
                }
            }
            plot("Recent battery level (%)",.green,recent) { $0.power.level.map(Double.init) }
        case .memory:
            let week = gauge.samples.filter { $0.time > Date().addingTimeInterval(-7*86400) }
            let intervals = zip(week,week.dropFirst()).filter { a,b in a.run == b.run && b.time.timeIntervalSince(a.time) > 0 && b.time.timeIntervalSince(a.time) < 95 && [1,2,4].contains(a.pressure ?? 0) }
            let minutes = intervals.reduce(0.0) { $0 + $1.1.time.timeIntervalSince($1.0.time)/60 }
            let stressed = intervals.filter { $0.0.pressure == 2 || $0.0.pressure == 4 }.reduce(0.0) { $0 + $1.1.time.timeIntervalSince($1.0.time)/60 }
            HStack { metric("Installed RAM","\(ProcessInfo.processInfo.physicalMemory / 1073741824) GB","memorychip"); metric("Swap used",value(current?.swapMB," MB"),"internaldrive") }
            card("Your workload · last seven days") {
                Text("\(Int(stressed)) of \(Int(minutes)) observed minutes at warning or critical pressure.")
                Text(minutes < 60 ? "Keep Pacekiln open during representative work to build an assessment." : stressed/minutes >= 0.1 ? "Memory pressure was frequent. Consider more RAM for your next Mac if these sessions reflect your usual work." : "Memory pressure was usually normal during recorded work.")
                    .foregroundStyle(.secondary)
            }
            plot("Swap usage (MB)",.purple,recent) { $0.swapMB.map(Double.init) }
        case .inspection:
            card("Device details") {
                Text("\(sysString("hw.model")) · \(ProcessInfo.processInfo.physicalMemory/1073741824) GB RAM")
                Text("Battery estimate \(value(power.health,"%")) · \(value(power.cycles)) cycles")
            }
            card("Hands-on inspection") {
                Picker("Display test",selection:$gauge.inspectionMode) {
                    ForEach(["Checklist","White","Black","Red","Green","Blue"],id:\.self) { Text($0) }
                }
                if gauge.inspectionMode != "Checklist" {
                    let colors:[String:Color] = ["White":.white,"Black":.black,"Red":.red,"Green":.green,"Blue":.blue]
                    (colors[gauge.inspectionMode] ?? .clear).frame(height:230).clipShape(.rect(cornerRadius:10))
                }
                ForEach(checks,id:\.self) { check in
                    Toggle(check,isOn:Binding(get:{ gauge.checked.contains(check) },set:{ if $0 { gauge.checked.insert(check) } else { gauge.checked.remove(check) } }))
                }
                Button("Export Inspection…") {
                    let lines = checks.map { "\(gauge.checked.contains($0) ? "Checked" : "Pending") · \($0)" }
                    gauge.export((["Pacekiln inspection · \(Date().formatted())",sysString("hw.model"),"Battery \(value(power.health,"%")) · \(value(power.cycles)) cycles"] + lines).joined(separator:"\n"))
                }
            }
        case .disk:
            card("Compare folder scans") {
                Button(gauge.busy ? "Scanning…" : "Scan Folder…") { gauge.scan() }.disabled(gauge.busy)
                if let last = gauge.scans.last {
                    Text(last.root).textSelection(.enabled)
                    let prior = gauge.scans.dropLast().last { $0.root == last.root }
                    Text(prior.map { "Compared with \($0.time.formatted(date:.abbreviated,time:.shortened)) · logical file sizes" } ?? "Scan this folder again to show changes in logical file sizes.").foregroundStyle(.secondary)
                    if last.errors > 0 || (prior?.errors ?? 0) > 0 { Text("Some entries could not be read. Totals may be incomplete.").foregroundStyle(.orange) }
                    let names = Set(last.sizes.keys).union(prior.map { Set($0.sizes.keys) } ?? [])
                    let delta = names.map { name in (name, (last.sizes[name] ?? 0) - (prior?.sizes[name] ?? 0)) }.sorted { abs($0.1) > abs($1.1) }
                    ForEach(Array(delta.prefix(30)),id:\.0) { row in
                        LabeledContent(row.0,value:(prior != nil && row.1 > 0 ? "+" : "") + ByteCountFormatter.string(fromByteCount:row.1,countStyle:.file))
                    }
                } else { Text("Choose a folder to save your first scan.").foregroundStyle(.secondary) }
            }
        case .performance:
            plot("CPU use (%)",.blue,recent) { $0.cpu }
            plot("Swap usage (MB)",.purple,recent) { $0.swapMB.map(Double.init) }
            let snapshot = gauge.selectedSample.flatMap { time in recent.min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) } } ?? current
            card("Top processes · \(snapshot?.time.formatted(date:.omitted,time:.shortened) ?? "—")") {
                if snapshot?.apps.isEmpty != false {
                    Text("Process details are sampled while this view is active.").foregroundStyle(.secondary)
                }
                ForEach(Array((snapshot?.apps ?? []).enumerated()),id:\.offset) { item in
                    LabeledContent(item.element.name,value:String(format:"%.1f%% CPU · %d MB",item.element.cpu,item.element.mb))
                }
            }
        case .sleep:
            plot("Battery level (%)",.green,recent) { $0.power.level.map(Double.init) }
            timeline(["Sleep"],empty:"Sleep and wake events appear while Pacekiln is running.")
        case .charger:
            HStack { metric("Adapter rating",value(power.adapter," W"),"powerplug"); metric("Net battery power",watts(power.watts),"bolt") }
            card("Compare charging setups") {
                if power.ac == false { Label("Connect a charger to save a reading.",systemImage:"powerplug").foregroundStyle(.secondary) }
                Text("Connect each charger under similar conditions and save a reading. Positive battery power indicates charging.")
                    .foregroundStyle(.secondary)
                Button("Save Charger Reading") {
                    guard purchases.hasPro else { return }
                    let p = Power.read()
                    guard p.ac == true else { gauge.notice = "Connect a charger before saving a reading."; return }
                    gauge.record("Charger","Charging setup","Adapter \(value(p.adapter," W")) · net battery \(watts(p.watts)) · charge \(value(p.level,"%"))")
                }.disabled(power.ac != true)
            }
            timeline(["Charger"],empty:"No saved charger readings.")
        case .hardware:
            timeline(["Hardware","Sleep"],empty:"Connect or disconnect a USB device to begin recording. Sleep and wake appear alongside hardware events.")
        case .health:
            HStack { metric("Estimated capacity",value(power.health,"%"),"battery.75percent"); metric("Cycle count",value(power.cycles),"arrow.trianglehead.clockwise") }
            card("Replacement guidance") {
                Text(power.condition.map { "Reported condition · \($0)" } ?? "Battery condition unavailable.")
                Text(power.health.map { $0 < 80 ? "Estimated capacity is below 80%. Consider a service assessment if runtime affects your work." : "Compare battery runtime and capacity over time before deciding on replacement." } ?? "Capacity telemetry is unavailable on this Mac.")
            }
            card("Battery wear · last 30 days") {
                Text("Chemical aging depends on time, temperature history, and charging patterns. Capacity estimates fluctuate. These observations can’t identify an app as the cause of permanent capacity loss.")
                Button(gauge.readingWear ? "Reading history…" : "Review Battery History") { gauge.refreshWearReport() }
                    .disabled(gauge.readingWear)
                if let report = gauge.wearReport { Text(report).textSelection(.enabled) }
                Text("Thermal pressure describes the whole Mac. Battery temperature is a separate measurement.").font(.caption).foregroundStyle(.secondary)
            }
            plot("Estimated capacity (%)",.green,recent) { $0.power.health.map(Double.init) }
        case .benchmark:
            card("60-second CPU workload") {
                Text("Unplug the Mac. Keep brightness and other apps similar between runs. Compare average battery draw and work completed across repeated runs. A short test cannot measure full-charge runtime.")
                    .foregroundStyle(.secondary)
                Button(gauge.benchmark ? "Test running…" : "Start Battery Test") { gauge.runBenchmark() }
                    .buttonStyle(.borderedProminent).disabled(gauge.benchmark || power.ac != false)
                if gauge.benchmark { ProgressView("Measuring battery draw…").controlSize(.small) }
            }
            timeline(["Benchmark"],empty:"Completed tests will appear here.")
        }
    }
}

#if !CAPTURE_QA
@main struct MacGaugeApp: App {
    @StateObject private var gauge = Gauge()
    var body: some Scene {
        Window("Pacekiln",id:"main") {
            Dashboard(gauge:gauge).frame(minWidth:800,minHeight:600)
        }.defaultSize(width:1100,height:760)
    }
}

#endif
