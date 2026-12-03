import SwiftUI
import Darwin

struct MemorySaverView: View {
    struct Entry: Identifiable {
        let pid: pid_t
        let name: String
        let launched: Date?
        let rss: Int
        var id: pid_t { pid }
    }
    @ObservedObject var relief: MemoryRelief
    @StateObject private var state = MemorySaverState()

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("Trim Pacekiln memory").font(.headline)
            Text("Discard reloadable diagnostic history and release unused allocator pages. Saved measurements stay on disk.")
                .foregroundStyle(.secondary)
            Button(relief.trimming ? "Trimming…" : "Trim Pacekiln Memory") {
                Task { await relief.trim() }
            }.disabled(relief.trimming)
            if let trimResult = relief.trimResult { Text(trimResult).foregroundStyle(.secondary) }
            Toggle("Auto-trim on memory pressure",isOn:$relief.automatic)
            Text("Responds to macOS memory warnings while Pacekiln is running.").font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text("Open applications").font(.headline)
                    Text("Quit an app normally to release its resources. Save your work when prompted.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh") { Task { await state.refresh() } }.disabled(state.loading)
            }
            if let message = state.message { Text(message).foregroundStyle(.secondary) }
            if state.loading { ProgressView().controlSize(.small) }
            if !state.loading && state.apps.isEmpty { Text("No other open applications found.").foregroundStyle(.secondary) }
            ForEach(state.apps) { entry in
                Divider()
                HStack {
                    Text(entry.name)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount:Int64(entry.rss) * 1024,countStyle:.memory))
                        .monospacedDigit().foregroundStyle(.secondary)
                    Button("Quit…") { state.pending = entry }
                }
            }
            Text("Figures show each app’s resident memory. Helpers and shared memory affect how much actually becomes available.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18).frame(maxWidth:.infinity,alignment:.leading)
        .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:17))
        .task { await state.refresh() }
        .alert("Quit \(state.pending?.name ?? "app")?",isPresented:Binding(
            get:{ state.pending != nil },set:{ if !$0 { state.pending = nil } }
        ),presenting:state.pending) { entry in
            Button("Cancel",role:.cancel) { state.pending = nil }
            Button("Request Quit",role:.destructive) {
                Task { await state.quit(entry) }
            }
        } message: { _ in Text("The app can ask you to save changes or cancel quitting.") }
    }
}

@MainActor final class MemorySaverState: ObservableObject {
    typealias Entry = MemorySaverView.Entry
    @Published var apps: [Entry] = []
    @Published var pending: Entry?
    @Published var message: String?
    @Published var loading = false
    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let output = await Task.detached(priority:.utility) {
            command("/bin/ps",["-A","-o","pid=,rss="])
        }.value
        var sizes: [pid_t:Int] = [:]
        for line in output.split(separator:"\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count == 2, let pid = pid_t(fields[0]), let size = Int(fields[1]) { sizes[pid] = size }
        }
        apps = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, app.processIdentifier != getpid(), app.bundleIdentifier != "com.apple.finder",
                  let name = app.localizedName, let rss = sizes[app.processIdentifier] else { return nil }
            return Entry(pid:app.processIdentifier,name:name,launched:app.launchDate,rss:rss)
        }.sorted { $0.rss > $1.rss }
        if output.isEmpty { message = "Process memory readings are unavailable." }
    }

    func quit(_ entry: Entry) async {
        pending = nil
        guard let app = NSRunningApplication(processIdentifier:entry.pid),
              let launched = entry.launched, app.launchDate == launched, !app.isTerminated else {
            message = "\(entry.name) is no longer available. Refreshing the list."
            await refresh()
            return
        }
        guard app.terminate() else {
            message = "\(entry.name) did not accept the quit request."
            return
        }
        message = "Quit requested for \(entry.name). Check the app for any save prompt."
        try? await Task.sleep(for:.seconds(1))
        await refresh()
        if app.isTerminated { message = "\(entry.name) quit." }
    }
}


@MainActor final class MemoryRelief: ObservableObject {
    @Published private(set) var trimming = false
    @Published private(set) var trimResult: String?
    @Published var automatic: Bool {
        didSet {
            defaults.set(automatic,forKey:"autoTrimOnPressure")
            configurePressureSource()
        }
    }
    var discardHistory: (() -> Void)?
    private let defaults: UserDefaults
    private var pressureSource: DispatchSourceMemoryPressure?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        automatic = defaults.bool(forKey:"autoTrimOnPressure")
        configurePressureSource()
    }

    private func configurePressureSource() {
        pressureSource?.cancel()
        pressureSource = nil
        guard automatic else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask:[.warning,.critical],queue:.main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in await self?.handlePressure() }
        }
        pressureSource = source
        source.resume()
    }

    func handlePressure() async {
        guard automatic else { return }
        await trim()
    }

    func trim() async {
        guard !trimming else { return }
        trimming = true
        defer { trimming = false }
        let before = Self.footprint()
        discardHistory?()
        let released = await Task.detached(priority:.utility) { malloc_zone_pressure_relief(nil,0) }.value
        let format: (Int64) -> String = { ByteCountFormatter.string(fromByteCount:$0,countStyle:.memory) }
        var result = "Allocator released " + format(Int64(released)) + "."
        if let before, let after = Self.footprint() {
            result += " Pacekiln footprint: " + format(before) + " → " + format(after) + "."
        }
        trimResult = result
    }

    // TASK_VM_INFO phys_footprint counts the memory charged to this process.
    private static func footprint() -> Int64? {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout.size(ofValue:info) / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let status = withUnsafeMutablePointer(to:&info) { pointer in
            pointer.withMemoryRebound(to:integer_t.self,capacity:capacity) {
                task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&count)
            }
        }
        return status == KERN_SUCCESS ? Int64(exactly:info.phys_footprint) : nil
    }

    deinit { pressureSource?.cancel() }
}
