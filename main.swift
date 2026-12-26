// Copy Speed: a small window with the speed, progress and time left of Finder copies.
// Read-only: it uses the progress Finder publishes (NSProgress) and the drives' byte counters (IOKit).
import AppKit
import IOKit
import SwiftUI

// MARK: - Drives

enum Drive {
    /// Total bytes read and written on the physical disk that holds the volume.
    static func counters(_ volume: String) -> (read: Double, written: Double)? {
        var fs = statfs()
        guard statfs(volume, &fs) == 0 else { return nil }
        let device = withUnsafeBytes(of: &fs.f_mntfromname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        guard let r = device.range(of: #"disk\d+"#, options: .regularExpression),
              let match = IOBSDNameMatching(kIOMainPortDefault, 0, String(device[r])) else { return nil }
        let media = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        guard let s = IORegistryEntrySearchCFProperty(media, kIOServicePlane, "Statistics" as CFString,
                                                      kCFAllocatorDefault, options) as? [String: Any],
              let r = s["Bytes (Read)"] as? NSNumber, let w = s["Bytes (Write)"] as? NSNumber else { return nil }
        return (r.doubleValue, w.doubleValue)
    }

    static func external() -> [URL] {
        let keys: [URLResourceKey] = [.volumeIsInternalKey, .volumeIsLocalKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? [])
            .filter { u in
                guard u.path.hasPrefix("/Volumes/"), let v = try? u.resourceValues(forKeys: Set(keys)) else { return false }
                return v.volumeIsInternal != true && v.volumeIsLocal == true
            }
    }
}

// MARK: - Measuring

/// Average speed over a time window, from a byte counter that only grows.
struct Meter {
    private var samples: [(t: Double, b: Double)] = []

    mutating func add(_ b: Double, at t: Double) {
        if let last = samples.last, b < last.b { samples.removeAll() }
        samples.append((t, b))
        samples.removeAll { t - $0.t > 90 }
    }

    func speed(over seconds: Double) -> Double? {
        guard let end = samples.last, let start = samples.first(where: { end.t - $0.t <= seconds + 0.5 }),
              end.t - start.t >= 1.5 else { return nil }
        return (end.b - start.b) / (end.t - start.t)
    }
}

final class Copy: Identifiable {
    enum State { case active, done, interrupted }
    let id: String
    let progress: Progress
    let folder: String
    var state = State.active
    var completed = 0.0, total = 0.0
    var meter = Meter()
    var history: [Double] = []
    private var first: (t: Double, b: Double)?
    private var lastUpdate = 0.0

    init(id: String, progress: Progress, folder: String) {
        self.id = id; self.progress = progress; self.folder = folder
    }

    private func number(_ key: String) -> Double? {
        (progress.userInfo[ProgressUserInfoKey(key)] as? NSNumber)?.doubleValue
    }

    var name: String {
        if let n = progress.userInfo[ProgressUserInfoKey("NSProgressFileDisplayNameKey")] as? String, !n.isEmpty { return n }
        return (progress.userInfo[.fileURLKey] as? URL)?.lastPathComponent ?? "Files"
    }

    var destination: String {
        let p = folder.split(separator: "/")
        return p.first == "Volumes" && p.count > 1 ? String(p[1]) : (p.last.map(String.init) ?? "Mac")
    }

    var verb: String {
        switch progress.fileOperationKind {
        case .downloading?, .receiving?: return "Downloading"
        case .decompressingAfterDownloading?: return "Extracting"
        default: return "Copying"
        }
    }

    func update(at t: Double) {
        guard state == .active else { return }
        total = number("NSProgressByteTotalCountKey") ?? Double(progress.totalUnitCount)
        completed = number("NSProgressByteCompletedCountKey") ?? Double(progress.completedUnitCount)
        meter.add(completed, at: t)
        if first == nil { first = (t, completed) }
        lastUpdate = t
        if let v = meter.speed(over: 4) { history.append(v); history = Array(history.suffix(120)) }
    }

    /// Since the app first saw the copy, which may be after it started.
    var averageSpeed: Double? {
        guard let first, lastUpdate - first.t >= 1.5 else { return nil }
        return (completed - first.b) / (lastUpdate - first.t)
    }

    var fraction: Double { total > 0 ? min(1, completed / total) : 0 }
    var secondsLeft: Double? {
        guard let v = meter.speed(over: 60), v > 10_000 else { return nil }
        return (total - completed) / v
    }
}

struct Activity: Identifiable { let id: String; let name: String; let read: Double; let write: Double }

final class Monitor: ObservableObject {
    @Published var copies: [Copy] = []
    @Published var drives: [Activity] = []
    /// Changes every second. Copies are classes, so without this SwiftUI would not redraw them.
    @Published var tick = 0
    private var meters: [String: (read: Meter, write: Meter)] = [:]
    private var subscriptions: [String: Any] = [:]
    private var order: [String] = []
    private var events: FSEventStreamRef?
    private var activity: NSObjectProtocol?

    func start() {
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Measuring copies")
        let home = NSHomeDirectory()
        for d in ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"] { watch("\(home)/\(d)", keep: true) }
        watchChanges(in: ["/Volumes", home])
        step()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(t, forMode: .common)
    }

    /// Finder publishes progress on the destination folder, so each folder has to be watched.
    private func watch(_ folder: String, keep: Bool = false) {
        guard subscriptions[folder] == nil else { return }
        subscriptions[folder] = Progress.addSubscriber(forFileURL: URL(fileURLWithPath: folder)) { [weak self] p in
            let operation = p.userInfo[ProgressUserInfoKey("FIOperationUUID")].map { "\($0)" }
            let id = operation ?? "\(ObjectIdentifier(p))"
            DispatchQueue.main.async { self?.begin(p, id: id, folder: folder) }
            return { DispatchQueue.main.async { self?.end(id) } }
        }
        if !keep {
            order.append(folder)
            if order.count > 200 { subscriptions.removeValue(forKey: order.removeFirst()).map(Progress.removeSubscriber) }
        }
    }

    /// Starts watching any folder where something changes, to catch copies into subfolders.
    private func watchChanges(in folders: [String]) {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info, let list = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            let me = Unmanaged<Monitor>.fromOpaque(info).takeUnretainedValue()
            for p in Set(list) where !p.contains("/Library/") && !p.contains("/.") {
                me.watch(p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p)
            }
        }
        guard let s = FSEventStreamCreate(nil, callback, &context, folders as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        events = s
    }

    private func begin(_ p: Progress, id: String, folder: String) {
        guard !copies.contains(where: { $0.id == id }) else { return }
        copies.removeAll { $0.state != .active }
        let c = Copy(id: id, progress: p, folder: folder)
        c.update(at: ProcessInfo.processInfo.systemUptime)
        copies.append(c)
    }

    private func end(_ id: String) {
        guard let c = copies.first(where: { $0.id == id }), c.state == .active else { return }
        c.update(at: ProcessInfo.processInfo.systemUptime)
        c.state = !c.progress.isCancelled && c.fraction > 0.999 ? .done : .interrupted
        tick += 1
    }

    private func step() {
        let t = ProcessInfo.processInfo.systemUptime
        copies.forEach { $0.update(at: t) }
        var now: [Activity] = []
        for u in Drive.external() {
            watch(u.path, keep: true)
            guard let c = Drive.counters(u.path) else { continue }
            var m = meters[u.path] ?? (Meter(), Meter())
            m.read.add(c.read, at: t); m.write.add(c.written, at: t)
            meters[u.path] = m
            now.append(Activity(id: u.path, name: u.lastPathComponent, read: m.read.speed(over: 4) ?? 0, write: m.write.speed(over: 4) ?? 0))
        }
        drives = now
        tick += 1
    }
}

// MARK: - Text

enum Format {
    static func number(_ v: Double, _ digits: Int) -> String { v.formatted(.number.precision(.fractionLength(digits))) }
    static func size(_ b: Double) -> String {
        b >= 1e9 ? "\(number(b / 1e9, 1)) GB" : b >= 1e6 ? "\(number(b / 1e6, 0)) MB" : "\(number(b / 1e3, 0)) KB"
    }
    static func speed(_ v: Double) -> String {
        v >= 1e9 ? "\(number(v / 1e9, 2)) GB/s" : v >= 1e7 ? "\(number(v / 1e6, 0)) MB/s" : "\(number(v / 1e6, 1)) MB/s"
    }
    static func timeLeft(_ s: Double) -> String {
        if s < 60 { return "Less than 1 min left" }
        let m = Int((s / 60).rounded())
        if m < 60 { return "About \(m) min left" }
        return "About \(m / 60) h" + (m % 60 > 0 ? " \(m % 60) min" : "") + " left"
    }
}

// MARK: - Window

struct Graph: View {
    let values: [Double]
    var body: some View {
        GeometryReader { g in
            let peak = max(values.max() ?? 1, 1)
            let step = g.size.width / 119
            let points = values.enumerated().map { i, v in
                CGPoint(x: g.size.width - CGFloat(values.count - 1 - i) * step, y: g.size.height * (1 - v / peak * 0.95))
            }
            if let a = points.first, let z = points.last, points.count > 1 {
                Path { p in
                    p.move(to: CGPoint(x: a.x, y: g.size.height)); points.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: z.x, y: g.size.height)); p.closeSubpath()
                }.fill(Color.accentColor.opacity(0.18))
                Path { p in p.move(to: a); points.dropFirst().forEach { p.addLine(to: $0) } }
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

/// How much of each copy is shown. The window picks the most that fits its height.
enum Detail { case full, noGraph, compact }

struct CopyView: View {
    let copy: Copy
    let tick: Int
    let detail: Detail

    private var speed: String { copy.meter.speed(over: 4).map(Format.speed) ?? "Measuring…" }
    private var amount: String { "\(Format.size(copy.completed)) of \(Format.size(copy.total))" }
    private var timeLeft: String { copy.secondsLeft.map(Format.timeLeft) ?? "Working out time…" }

    var body: some View {
        if detail == .compact { compact } else { large }
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(copy.name).font(.headline).lineLimit(1).truncationMode(.middle).help(copy.name)
                Text(copy.state == .active ? "\(copy.verb) to \(copy.destination)" : "To \(copy.destination)")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            if copy.state == .active {
                Text(speed).font(.system(size: 38, weight: .semibold)).monospacedDigit().lineLimit(1)
                if detail == .full { Graph(values: copy.history).frame(minHeight: 44, idealHeight: 44, maxHeight: .infinity) }
            } else {
                status.font(.title2)
            }
            ProgressView(value: copy.fraction)
            HStack {
                Text(amount)
                Spacer()
                Text("\(Int(copy.fraction * 100))%")
            }.monospacedDigit().lineLimit(1)
            HStack {
                if copy.state == .active { Text(timeLeft) }
                Spacer()
                if let v = copy.averageSpeed {
                    Text("Average \(Format.speed(v))").monospacedDigit().help("Average since Copy Speed first saw this copy")
                }
            }.foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var compact: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(copy.name).lineLimit(1).truncationMode(.middle).help(copy.name)
                Spacer()
                if copy.state == .active { Text(speed).monospacedDigit().fixedSize() } else { status.fixedSize() }
            }.font(.headline)
            ProgressView(value: copy.fraction)
            HStack {
                Text(amount)
                Spacer()
                Text(copy.state == .active ? timeLeft : "\(Int(copy.fraction * 100))%")
            }.font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }
    }

    @ViewBuilder private var status: some View {
        if copy.state == .done {
            Label("Done", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Label("Interrupted", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

struct MainView: View {
    @ObservedObject var monitor: Monitor
    var body: some View {
        ViewThatFits(in: .vertical) {
            content(.full)
            content(.noGraph)
            content(.compact)
            ScrollView { content(.compact) }
        }
        .frame(minWidth: 320, idealWidth: 360, maxWidth: .infinity, minHeight: 100, maxHeight: .infinity, alignment: .topLeading)
    }

    private func content(_ detail: Detail) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if monitor.copies.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No copy in progress").font(.headline)
                    Text("Copy a file in Finder and its speed shows up here.").foregroundStyle(.secondary)
                }
            }
            ForEach(monitor.copies) { CopyView(copy: $0, tick: monitor.tick, detail: detail) }
            if detail != .full || !monitor.copies.contains(where: { $0.state == .active }) { Spacer(minLength: 0) }
            if !monitor.drives.isEmpty {
                Divider()
                ForEach(monitor.drives) { d in
                    HStack(spacing: 10) {
                        Label(d.name, systemImage: "externaldrive").lineLimit(1)
                        Spacer()
                        if d.read > 100_000 { Text("reading \(Format.speed(d.read))") }
                        if d.write > 100_000 { Text("writing \(Format.speed(d.write))") }
                        if max(d.read, d.write) <= 100_000 { Text("idle") }
                    }.font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
        .padding(detail == .compact ? 14 : 20)
    }
}

struct KeepOnTopToggle: View {
    @AppStorage("keepOnTop") private var on = true
    var body: some View {
        Toggle("Keep on top", isOn: $on).toggleStyle(.checkbox).controlSize(.small).padding(.trailing, 12)
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    let monitor = Monitor()
    let arguments = CommandLine.arguments
    var window: NSWindow!

    func applicationDidFinishLaunching(_ n: Notification) {
        if arguments.contains("--log") { return log() }

        let menu = NSMenu(), item = NSMenuItem(), sub = NSMenu()
        sub.addItem(withTitle: "Keep on Top", action: #selector(toggleKeepOnTop), keyEquivalent: "t")
        sub.addItem(.separator())
        sub.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        sub.addItem(withTitle: "Quit Copy Speed", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = sub; menu.addItem(item); NSApp.mainMenu = menu

        let c = NSHostingController(rootView: MainView(monitor: monitor))
        c.sizingOptions = .minSize
        window = NSWindow(contentViewController: c)
        window.setContentSize(NSSize(width: 360, height: 320))
        window.title = "Copy Speed"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        let toggle = NSTitlebarAccessoryViewController()
        toggle.layoutAttribute = .trailing
        toggle.view = NSHostingView(rootView: KeepOnTopToggle())
        toggle.view.frame.size = toggle.view.fittingSize
        window.addTitlebarAccessoryViewController(toggle)
        UserDefaults.standard.register(defaults: ["keepOnTop": true])
        NotificationCenter.default.addObserver(self, selector: #selector(applyKeepOnTop), name: UserDefaults.didChangeNotification, object: nil)
        applyKeepOnTop()
        window.center()
        if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count { return snapshot(to: arguments[i + 1]) }
        window.setFrameAutosaveName("main")
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        monitor.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    private var keepOnTop: Bool { UserDefaults.standard.bool(forKey: "keepOnTop") }

    @objc private func toggleKeepOnTop() { UserDefaults.standard.set(!keepOnTop, forKey: "keepOnTop") }

    /// On top, the window also follows you to every desktop. Otherwise it behaves like any other window.
    @objc private func applyKeepOnTop() {
        DispatchQueue.main.async { [self] in
            window.level = keepOnTop ? .floating : .normal
            window.collectionBehavior = keepOnTop ? [.canJoinAllSpaces] : []
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleKeepOnTop) { item.state = keepOnTop ? .on : .off }
        return true
    }

    /// `--log`: no window, prints one line per copy every second.
    private func log() {
        setlinebuf(stdout)
        monitor.start()
        let t = Timer(timeInterval: 1, repeats: true) { [self] _ in
            for c in monitor.copies {
                let speed = c.meter.speed(over: 4).map(Format.speed) ?? "-"
                let average = c.averageSpeed.map(Format.speed) ?? "-"
                print("\(c.name)\t\(c.destination)\t\(c.state)\t\(Int(c.completed))/\(Int(c.total))\t\(speed)\taverage \(average)\t\(c.secondsLeft.map(Format.timeLeft) ?? "-")")
            }
        }
        RunLoop.main.add(t, forMode: .common)
    }

    /// `--snapshot file.png`: draws the window with sample data, for the README.
    private func snapshot(to file: String) {
        let p = Progress(totalUnitCount: 48_000_000_000)
        p.setUserInfoObject("Holiday videos.zip", forKey: ProgressUserInfoKey("NSProgressFileDisplayNameKey"))
        let c = Copy(id: "sample", progress: p, folder: "/Volumes/USB Drive")
        for i in 0..<124 {
            let x = Double(i)
            p.completedUnitCount += Int64(1e6 * (118 + 14 * sin(x / 7) + 9 * sin(x / 2.3) - (x > 70 && x < 84 ? 45 : 0)))
            c.update(at: x)
        }
        monitor.copies = [c]
        monitor.drives = [Activity(id: "sample", name: "USB Drive", read: 0, write: c.meter.speed(over: 4) ?? 0)]
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
            if let v = window.contentView?.superview, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
            }
            NSApp.terminate(nil)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(CommandLine.arguments.contains("--log") ? .prohibited : .regular)
app.run()
