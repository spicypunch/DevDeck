import DevDeckCore
import Foundation

/// 기기 하나의 로그. 화면에는 최근 줄만 두고 전체는 파일로 흘려보낸다.
@MainActor
final class LogSession: ObservableObject {
    static let capacity = 50_000
    private static let slack = 5_000

    let device: Device
    @Published private(set) var running = false
    @Published private(set) var note = ""
    @Published private(set) var shownCount = 0
    @Published private(set) var totalCount = 0
    @Published var paused = false { didSet { if !paused { flush() } } }
    @Published var follow = true
    /// 기기를 오가도 검색 조건이 남도록 화면이 아니라 여기에 둔다.
    @Published var query = "" { didSet { updateFilter() } }
    @Published var level = LogLevel.verbose { didSet { updateFilter() } }
    @Published var hideSystem = UserDefaults.standard.object(forKey: "hideSystem") as? Bool ?? true {
        didSet { UserDefaults.standard.set(hideSystem, forKey: "hideSystem"); updateFilter() }
    }
    private var filter = LogFilter()
    @Published var selected: LogEntry?
    @Published private(set) var apps: [InstalledApp] = []
    @Published private(set) var app: InstalledApp?
    @Published private(set) var consoleMode = false
    @Published private(set) var loadingApps = false

    /// SwiftUI를 거치지 않고 표에 바로 알린다. (앞에서 잘린 줄 수, 전체 새로고침 여부)
    var onChange: ((Int, Bool) -> Void)?
    private(set) var shown: [LogEntry] = []
    private var all: [LogEntry] = []
    private var nextID = 0
    private var streams: [StreamProcess] = []
    private var generation = 0
    private var wanted = false
    private var lastLogcatTime: String?
    private let inbox = Inbox()
    private var timer: Timer?
    let file: URL

    init(device: Device) {
        self.device = device
        let safe = device.name.replacingOccurrences(of: "/", with: "-")
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        file = LogFiles.directory.appendingPathComponent("\(safe)-\(f.string(from: Date())).log")
        inbox.open(file)
        updateFilter()
        timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    private var defaultsKey: String { "app.\(device.platform.rawValue)" }

    func loadAppsAndStart() async {
        guard device.ready else { note = "기기에서 USB 디버깅을 허용해 주세요."; return }
        Task { await Capture.prepare(device) }
        await reloadApps()
        let saved = UserDefaults.standard.string(forKey: defaultsKey)
        app = apps.first { $0.id == saved }
        start()
    }

    /// 방금 설치한 앱으로 바꿔 보여 준다.
    func show(app id: String, launch: Bool) async {
        UserDefaults.standard.set(id, forKey: defaultsKey)
        Task { await Capture.prepare(device) }
        await reloadApps()
        guard let a = apps.first(where: { $0.id == id }) else { note = "설치한 앱을 목록에서 찾지 못했습니다."; return }
        if launch || a != app || !running {
            app = a
            // 기기는 쌓인 로그를 처음부터 훑어 10초쯤 걸리기도 한다. 방금 켠 앱이라 최근 것만 받으면 된다.
            lastLogcatTime = String(format: "%.3f", Date().timeIntervalSince1970 - 60)
            clear()
            start(console: launch)
        }
    }

    func reloadApps() async {
        loadingApps = true
        apps = await DeviceLister.apps(on: device)
        loadingApps = false
        // 다시 설치하면 uid가 바뀐다.
        if let a = app, let fresh = apps.first(where: { $0.id == a.id }), fresh != a { app = fresh; if running { start() } }
    }

    func select(_ a: InstalledApp?) {
        app = a
        UserDefaults.standard.set(a?.id ?? "", forKey: defaultsKey)
        lastLogcatTime = nil
        clear()
        start()
    }

    /// console: 앱을 새로 실행해 println까지 받는다(iOS 전용).
    func start(console: Bool = false) {
        stopStreams()
        wanted = true
        consoleMode = console && app != nil && device.platform != .android
        note = ""
        generation += 1
        do {
            switch device.platform {
            case .android:
                guard let adb = Tools.adb else { throw AppError("adb를 찾지 못했습니다.") }
                var args = ["-s", device.id, "logcat", "-v", "threadtime", "-v", "year"]
                if let uid = app?.uid { args.append("--uid=" + uid) }
                // -T 개수는 앱 필터보다 먼저 적용돼, 앱을 골랐을 때는 기기에 남은 로그를 모두 받는다.
                if let t = lastLogcatTime { args += ["-T", t] } else if app == nil { args += ["-T", "3000"] }
                try launch(adb, args, LogParser(.logcat))
                if app != nil, lastLogcatTime == nil { showReading() }
            case .iphone:
                if Tools.idevicesyslog != nil {
                    try launchSyslog()
                } else if !consoleMode {
                    throw AppError("iPhone 시스템 로그에는 libimobiledevice가 필요합니다. 터미널에서 brew install libimobiledevice")
                }
                if consoleMode, let app {
                    try launch(Tools.xcrun, ["devicectl", "device", "process", "launch", "--console", "--terminate-existing",
                                             "--device", device.id, app.id], LogParser(.console), isConsole: true)
                }
            case .simulator:
                var args = ["simctl", "spawn", device.id, "log", "stream", "--style", "ndjson", "--level", "debug"]
                if let exe = app?.executable { args += ["--predicate", "process == \"\(exe)\""] }
                try launch(Tools.xcrun, args, LogParser(.simulator, dropNSLog: consoleMode))
                if consoleMode, let app {
                    try launch(Tools.xcrun, ["simctl", "launch", "--console-pty", "--terminate-running-process", device.id, app.id],
                               LogParser(.console), isConsole: true)
                }
            }
            running = true
        } catch {
            stopStreams()
            note = error.localizedDescription
        }
    }

    /// 앱을 고르면 기기가 지난 로그를 훑는 동안 화면이 비어 있어, 멈춘 것처럼 보이지 않게 알린다.
    private static let reading = "기기에 쌓인 로그를 읽는 중입니다…"
    private func showReading() {
        note = Self.reading
        let gen = generation
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, self.generation == gen, self.note == Self.reading else { return }
            self.note = ""
        }
    }

    private func launchSyslog() throws {
        guard let tool = Tools.idevicesyslog else { return }
        var args = ["-u", device.id, "--no-colors", "-x"]
        if let exe = app?.executable { args += ["-p", exe] }
        try launch(tool, args, LogParser(.syslog, dropNSLog: consoleMode))
    }

    /// iPhone 화면을 캡처하면 USB 구성이 바뀌며 시스템 로그가 끊긴다. println 연결은 두고 이쪽만 다시 붙인다.
    private func reattachSyslog(_ gen: Int) async {
        try? await Task.sleep(for: .seconds(2))
        guard generation == gen, consoleMode else { return }
        try? launchSyslog()
    }

    private func launch(_ exe: String, _ args: [String], _ parser: LogParser, isConsole: Bool = false) throws {
        let gen = generation, inbox = inbox
        let p = try StreamProcess(exe, args, onLines: { lines in
            inbox.add(lines.compactMap(parser.parse), generation: gen)
        }, onExit: { [weak self] code in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                if isConsole {
                    // 앱을 새로 띄우지 않는 일반 로그로 돌아가 계속 받는다.
                    self.start()
                    self.note = code == 0 ? "앱이 종료되어 println 로그가 멈췄습니다." : "앱이 종료됐거나 실행하지 못했습니다. (코드 \(code))"
                } else if self.consoleMode, self.device.platform == .iphone {
                    self.streams.removeAll { !$0.isRunning }
                    await self.reattachSyslog(gen)
                } else {
                    self.stopStreams()
                    self.note = "연결이 끊겼습니다. 다시 연결되면 이어서 받습니다."
                }
            }
        })
        inbox.generation = gen
        streams.append(p)
    }

    private func stopStreams() {
        generation += 1
        // 아직 표에 옮기지 않은 줄까지 살린다.
        streams.forEach { $0.kill() }
        streams = []
        running = false
        consoleMode = false
    }

    func stop() { wanted = false; stopStreams(); note = "멈춤" }

    /// 연결이 돌아왔을 때 자동으로 다시 붙는다.
    func resumeIfNeeded() { if wanted, !running { start() } }

    func close() {
        stopStreams()
        timer?.invalidate()
        inbox.close()
    }

    func clear() {
        all = []; shown = []; selected = nil
        shownCount = 0; totalCount = 0
        inbox.discard()
        onChange?(0, true)
    }

    private func flush() {
        guard !paused else { return }
        var new = inbox.take()
        guard !new.isEmpty else { return }
        if note == Self.reading { note = "" }
        for i in new.indices { new[i].id = nextID; nextID += 1 }
        if device.platform == .android, let t = new.last(where: { !$0.pid.isEmpty })?.time {
            lastLogcatTime = "\(Calendar.current.component(.year, from: Date()))-\(t)"
        }
        all.append(contentsOf: new)
        shown.append(contentsOf: new.lazy.filter(filter.matches))
        var dropped = 0
        if all.count > Self.capacity + Self.slack {
            all.removeFirst(all.count - Self.capacity)
            let oldest = all[0].id
            dropped = shown.firstIndex { $0.id >= oldest } ?? shown.count
            shown.removeFirst(dropped)
        }
        shownCount = shown.count
        totalCount = all.count
        onChange?(dropped, false)
    }

    private func updateFilter() {
        let new = LogFilter(query: query, minLevel: level, hideSystem: device.platform != .android && hideSystem)
        if new != filter { filter = new; refilter() }
    }

    private func refilter() {
        shown = all.filter(filter.matches)
        shownCount = shown.count
        onChange?(0, true)
    }

    var exportText: String { shown.map(\.line).joined(separator: "\n") + "\n" }
}

enum LogFiles {
    static let directory: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("DevDeck/Logs")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// 3일 지난 로그 파일은 지운다.
    static func cleanUp() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for f in files where f.pathExtension == "log" {
            let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if Date().timeIntervalSince(date) > 3 * 86_400 { try? FileManager.default.removeItem(at: f) }
        }
    }
}

/// 로그 스트림과 화면 사이의 대기줄. 일시정지 중에도 넘치지 않게 최근 것만 둔다.
private final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [LogEntry] = []
    private var handle: FileHandle?
    private var written = 0
    private var current = 0

    var generation: Int {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }

    func open(_ url: URL) {
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        handle = try? FileHandle(forWritingTo: url)
    }

    func add(_ e: [LogEntry], generation g: Int) {
        guard !e.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        // 앱을 바꾼 뒤 늦게 도착한 이전 스트림의 줄은 섞지 않는다.
        guard g >= current else { return }
        items.append(contentsOf: e)
        if items.count > LogCapacity.max * 2 { items.removeFirst(items.count - LogCapacity.max) }
        // 파일은 200MB까지만 쓴다.
        if written < 200_000_000 {
            let data = Data((e.map(\.line).joined(separator: "\n") + "\n").utf8)
            try? handle?.write(contentsOf: data)
            written += data.count
        }
    }

    func take() -> [LogEntry] { lock.lock(); defer { items = []; lock.unlock() }; return items }
    func discard() { _ = take() }
    func close() { lock.lock(); try? handle?.close(); handle = nil; lock.unlock() }
}

private enum LogCapacity { static let max = 50_000 }
