import DevDeckCore
import Foundation

/// 프로젝트 하나의 빌드와 실행.
@MainActor
final class BuildModel: ObservableObject {
    enum Phase: Equatable { case idle, building(String), running }
    enum Mode: String, CaseIterable { case debug, profile, release }

    let path: String
    let console = ConsoleBuffer()
    @Published private(set) var configs: [BuildConfig] = []
    @Published private(set) var scanned = false
    @Published private(set) var phase = Phase.idle { didSet { if phase == .idle { Self.release(self) } } }
    @Published private(set) var since = Date()
    @Published private(set) var result: (ok: Bool, text: String)?
    @Published private(set) var reloading = false
    @Published private(set) var searching = false
    @Published var deviceID: String? { didSet { if deviceID != oldValue { save("device", deviceID) } } }
    @Published private var chosen: [String: String]
    @Published var mode: Mode { didSet { save("mode", mode.rawValue) } }
    private var extra: [BuildConfig] = []

    /// 두 프로젝트를 함께 빌드하면 메모리가 모자라기 쉬워 하나씩만 돌린다.
    private static weak var active: BuildModel?
    private static func release(_ m: BuildModel) { if active === m { active = nil } }

    private var stream: StreamProcess?
    private var run = 0
    private var appID: String?
    private var requests = 0
    private var products: [String: Projects.Product] = [:]

    init(path: String) {
        self.path = path
        let d = UserDefaults.standard
        deviceID = d.string(forKey: "build.device." + path)
        chosen = d.dictionary(forKey: "build.config." + path) as? [String: String] ?? [:]
        mode = Mode(rawValue: d.string(forKey: "build.mode." + path) ?? "") ?? .debug
    }

    private func save(_ key: String, _ value: Any?) { UserDefaults.standard.set(value, forKey: "build.\(key)." + path) }

    // MARK: 고르기

    /// IDE에서 구성을 더하거나 브랜치를 바꾸면 목록이 달라져, 화면을 열 때마다 다시 읽는다.
    func scan() async {
        let p = path
        let found = await Task.detached { Projects.configs(in: p) }.value
        let all = found + extra.filter { e in !found.contains { $0.id == e.id } }
        if all != configs { configs = all }
        scanned = true
    }

    func loadAllVariants() {
        guard !searching, phase == .idle else { return }
        guard claim() else { return }
        searching = true
        Task {
            do { extra = try await Projects.allVariants(path); await scan(); result = (true, "안드로이드 빌드 종류 \(extra.count)개를 찾았습니다.") }
            catch { result = (false, "빌드 종류를 불러오지 못했습니다. \(error.localizedDescription)") }
            searching = false
            Self.release(self)
        }
    }

    func usable(_ devices: [Device]) -> [Device] {
        devices.filter { d in d.ready && configs.contains { $0.supports(d.platform) } }
    }
    func device(_ devices: [Device]) -> Device? {
        let list = usable(devices)
        return list.first { $0.id == deviceID } ?? list.first
    }
    func configs(for d: Device?) -> [BuildConfig] { d.map { d in configs.filter { $0.supports(d.platform) } } ?? [] }
    private func slot(_ d: Device) -> String { d.platform == .android ? "android" : "ios" }
    func config(for d: Device?) -> BuildConfig? {
        guard let d else { return nil }
        let list = configs(for: d)
        return list.first { $0.id == chosen[slot(d)] } ?? list.first
    }
    func choose(_ id: String, for d: Device) { chosen[slot(d)] = id; save("config", chosen) }

    // MARK: 실행

    private func claim() -> Bool {
        if let other = Self.active, other !== self {
            result = (false, "\((other.path as NSString).lastPathComponent) 빌드가 끝난 뒤 다시 눌러 주세요.")
            return false
        }
        Self.active = self
        return true
    }

    func start(_ c: BuildConfig, on d: Device) {
        guard phase == .idle, !searching, claim() else { return }
        run += 1
        let id = run
        console.reset(LogFiles.directory.appendingPathComponent("build-\((path as NSString).lastPathComponent).log"))
        result = nil
        since = Date()
        phase = .building("빌드 중")
        console.add(["▶ \(c.name) → \(d.name)"])
        Task {
            do {
                switch c.kind {
                case .gradle(let tasks, let args): try await gradle(c, tasks, args, d, id)
                case .xcode(let container, let scheme, let configuration): try await xcode(c, container, scheme, configuration, d, id)
                case .flutter(let target, let args): try await flutter(c, target, args, d, id)
                }
            } catch {
                guard run == id else { return }
                finish(false, error.localizedDescription)
            }
        }
    }

    private func finish(_ ok: Bool, _ text: String) {
        let s = Int(Date().timeIntervalSince(since))
        result = (ok, text + (s >= 60 ? " (\(s / 60)분 \(s % 60)초)" : " (\(s)초)"))
        console.add([(ok ? "✓ " : "✗ ") + result!.text])
        stream = nil
        appID = nil
        reloading = false
        phase = .idle
    }

    /// 명령이 끝날 때까지 출력을 화면에 흘린다.
    private func step(_ title: String, _ exe: String, _ args: [String], cwd: String, env: [String: String] = [:], xcode: Bool = false, id: Int) async throws {
        guard run == id else { throw CancellationError() }
        phase = .building(title)
        let console = console
        var filter = XcodeFilter()
        let code: Int32 = try await withCheckedThrowingContinuation { cont in
            do {
                stream = try StreamProcess(exe, args, cwd: cwd, env: Tools.buildEnvironment(for: cwd).merging(env) { $1 }, onLines: { lines in
                    console.add(xcode ? lines.filter { filter.keep($0) } : lines, full: lines)
                }, onExit: { cont.resume(returning: $0) })
            } catch { cont.resume(throwing: error) }
        }
        guard run == id else { throw CancellationError() }
        if code != 0 { throw AppError("\(title) 실패") }
    }

    private func gradle(_ c: BuildConfig, _ tasks: [String], _ args: [String], _ d: Device, _ id: Int) async throws {
        guard let adb = Tools.adb else { throw AppError("adb를 찾지 못했습니다.") }
        try await step("빌드", "/bin/sh", ["gradlew", "--console=plain"] + args + tasks, cwd: c.root, env: ["ANDROID_SERIAL": d.id], id: id)
        let root = c.root
        let app = await Task.detached { Projects.applicationID(root: root, tasks: tasks) }.value
        if Projects.needsLaunch(tasks) {
            guard let app else { throw AppError("설치했지만 앱 이름을 찾지 못해 실행하지 못했습니다.") }
            try await step("앱 실행", adb, ["-s", d.id, "shell", "monkey", "-p", app, "-c", "android.intent.category.LAUNCHER", "1"], cwd: root, id: id)
        }
        finish(true, "설치하고 실행했습니다")
        if let app { AppModel.shared.showLogs(of: app, on: d, launch: false, from: path) }
    }

    private func xcode(_ c: BuildConfig, _ container: String, _ scheme: String, _ configuration: String, _ d: Device, _ id: Int) async throws {
        let base = [container.hasSuffix(".xcworkspace") ? "-workspace" : "-project", container, "-scheme", scheme,
                    "-configuration", configuration, "-destination", "id=\(d.id)"]
        try await step("빌드", Tools.xcrun, ["xcodebuild"] + base + ["build"], cwd: c.root, xcode: true, id: id)
        phase = .building("앱 찾기")
        let key = c.id + configuration + d.platform.rawValue
        if products[key].map({ !FileManager.default.fileExists(atPath: $0.path) }) ?? true {
            let r = await Proc.run(Tools.xcrun, ["xcodebuild"] + base + ["-showBuildSettings", "-json"], cwd: c.root, env: Tools.buildEnvironment(for: c.root), timeout: 180)
            products[key] = Projects.product(r.data)
        }
        guard run == id else { return }
        guard let p = products[key] else { throw AppError("빌드된 앱을 찾지 못했습니다.") }
        try await step("설치", Tools.xcrun, d.platform == .iphone ? ["devicectl", "device", "install", "app", "--device", d.id, p.path]
            : ["simctl", "install", d.id, p.path], cwd: c.root, id: id)
        finish(true, "설치했습니다. 앱을 실행합니다")
        // 로그 화면이 콘솔에 붙여 실행해야 println까지 보인다.
        AppModel.shared.showLogs(of: p.bundleID, on: d, launch: true, from: path)
    }

    // MARK: 플러터

    private func flutter(_ c: BuildConfig, _ target: String?, _ args: [String], _ d: Device, _ id: Int) async throws {
        guard let tool = Projects.flutterTool(c.root) else { throw AppError("flutter를 찾지 못했습니다.") }
        var all = ["run", "--machine", "-d", d.id] + args
        if let target { all += ["-t", target] }
        if !args.contains(where: { ["--debug", "--profile", "--release"].contains($0) }) { all.append("--" + mode.rawValue) }
        stream = try StreamProcess(tool, all, cwd: c.root, env: Tools.buildEnvironment(for: c.root), interactive: true, onLines: { [weak self, console] lines in
            var shown: [String] = [], events: [FlutterEvent] = []
            for l in lines {
                let e = FlutterEvent.parse(l)
                switch e {
                case .log(let t): if !t.isEmpty { shown += t.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
                case .progress(let t): shown.append(t); events.append(e)
                case .ignored: break
                default: events.append(e)
                }
            }
            console.add(shown.filter { !FlutterEvent.isNoise($0) }, full: shown)
            if !events.isEmpty { Task { @MainActor [events] in self?.handle(events, id) } }
        }, onExit: { [weak self] code in
            Task { @MainActor in
                guard let self, self.run == id, self.phase != .idle else { return }
                let started = self.phase == .running
                self.finish(started || code == 0, started ? "앱 연결이 끝났습니다" : code == 0 ? "끝났습니다" : "빌드 실패")
            }
        })
    }

    private func handle(_ events: [FlutterEvent], _ id: Int) {
        guard run == id, phase != .idle else { return }
        for e in events {
            switch e {
            case .appStart(let a): appID = a
            case .progress(let t): if phase != .running { phase = .building(t.trimmingCharacters(in: ["."])) }
            case .started:
                phase = .running
                // 빌드는 끝났으니 다른 프로젝트를 빌드할 수 있다.
                Self.release(self)
            case .stopped(let error): if let error { console.add(["Error: " + error]) }
            case .log, .ignored: break
            }
        }
    }

    func reload(full: Bool) {
        guard phase == .running, let appID, !reloading, let stream else { return }
        reloading = true
        requests += 1
        let id = run
        console.add([full ? "↻ 핫 리스타트" : "⚡︎ 핫 리로드"])
        stream.send(FlutterEvent.request(requests, "app.restart", ["appId": appID, "fullRestart": full, "pause": false, "reason": "manual"]))
        // 응답은 콘솔에 찍힌다. 연달아 누르는 것만 막는다.
        Task { try? await Task.sleep(for: .seconds(full ? 2 : 1)); if run == id { reloading = false } }
    }

    // MARK: 멈추기

    func stop() {
        guard phase != .idle, let s = stream else { return }
        let wasRunning = phase == .running
        if let appID, wasRunning { requests += 1; s.send(FlutterEvent.request(requests, "app.stop", ["appId": appID])) } else { s.stop() }
        run += 1
        finish(true, wasRunning ? "앱을 껐습니다" : "빌드를 멈췄습니다")
        Task { try? await Task.sleep(for: .seconds(5)); s.stop() }
    }

    func close() { run += 1; stream?.stop() }

    func stopGradle() {
        guard phase == .idle, claim() else { return }
        phase = .building("Gradle 끄는 중")
        let root = FileManager.default.fileExists(atPath: path + "/gradlew") ? path : path + "/android"
        Task {
            let r = await Proc.run("/bin/sh", ["gradlew", "--stop"], cwd: root, env: Tools.buildEnvironment(for: root))
            phase = .idle
            result = (r.ok, r.ok ? "Gradle을 껐습니다. 다음 빌드는 시작이 조금 느립니다." : r.message)
        }
    }
    var hasGradle: Bool { ["/gradlew", "/android/gradlew"].contains { FileManager.default.fileExists(atPath: path + $0) } }
}

/// 빌드 출력. 화면에는 최근 줄만, 파일에는 전부 남긴다.
final class ConsoleBuffer: @unchecked Sendable {
    static let capacity = 20_000
    private let lock = NSLock()
    private var all: [String] = []
    private var fresh: [String] = []
    private var cleared = false
    private var handle: FileHandle?
    private(set) var file: URL?

    func reset(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        all = []; fresh = []; cleared = true
        try? handle?.close()
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        handle = try? FileHandle(forWritingTo: url)
        file = url
    }

    func add(_ lines: [String], full: [String]? = nil) {
        lock.lock(); defer { lock.unlock() }
        try? handle?.write(contentsOf: Data(((full ?? lines).joined(separator: "\n") + "\n").utf8))
        all += lines; fresh += lines
        if all.count > Self.capacity + 2_000 { all.removeFirst(all.count - Self.capacity) }
        if fresh.count > Self.capacity { fresh.removeFirst(fresh.count - Self.capacity) }
    }

    /// 새로 붙일 줄과, 화면을 먼저 비워야 하는지.
    func take() -> (lines: [String], clear: Bool) {
        lock.lock(); defer { fresh = []; cleared = false; lock.unlock() }
        return (fresh, cleared)
    }
    /// 화면을 새로 만들 때 처음부터 다시 그린다.
    func rewind() { lock.lock(); fresh = all; cleared = true; lock.unlock() }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return all }
}
