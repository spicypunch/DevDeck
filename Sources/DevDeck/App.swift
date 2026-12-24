import DevDeckCore
import SwiftUI

@main
struct DevDeckApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        Window("DevDeck", id: "main") {
            RootView(model: model, capture: model.capture).frame(minWidth: 900, minHeight: 520)
        }
        .defaultSize(width: 1240, height: 780)
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    private var term: DispatchSourceSignal?
    private var awake: NSObjectProtocol?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        // 다른 창 뒤에 있으면 macOS가 앱을 재워 로그와 빌드 표시가 몇 초씩 늦는다. 맥의 잠자기는 막지 않는다.
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "로그와 빌드 표시")
        // kill로 꺼도 로그 프로세스와 녹화를 정리하고 끝낸다.
        signal(SIGTERM, SIG_IGN)
        term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term?.setEventHandler {
            // 시트가 떠 있으면 종료가 막힌다.
            for w in NSApp.windows { if let sheet = w.attachedSheet { w.endSheet(sheet) } }
            NSApp.terminate(nil)
        }
        term?.resume()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        let m = AppModel.shared
        m.sessions.values.forEach { $0.close() }
        m.builds.values.forEach { $0.close() }
        // 녹화 중에 끄면 기기에 녹화가 남으므로 정리하고 끝낸다.
        guard let r = m.capture.recording else { return .terminateNow }
        Task { @MainActor in
            _ = try? await r.recorder.stop()
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    enum Selection: Hashable { case device(String), repo(String) }

    @Published var devices: [Device] = []
    @Published var repos: [GitRepo] = []
    /// 고정한 프로젝트의 경로. 고정을 풀면 원래 자리로 돌아가도록 repos의 순서는 건드리지 않는다.
    @Published private(set) var pins = UserDefaults.standard.stringArray(forKey: "pins") ?? []
    var pinned: [GitRepo] { pins.compactMap { p in repos.first { $0.path == p } } }
    var unpinned: [GitRepo] { repos.filter { !pins.contains($0.path) } }
    @Published var selection: Selection? { didSet { open() } }
    @Published private(set) var sessions: [String: LogSession] = [:]
    private var gits: [String: GitModel] = [:]
    private(set) var builds: [String: BuildModel] = [:]
    let capture = CaptureModel()
    private let lister = DeviceLister()

    init() {
        LogFiles.cleanUp()
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("DevDeck"))
        let saved = UserDefaults.standard.stringArray(forKey: "repos")
            ?? []
        repos = saved.map(GitRepo.init)
        Task { [weak self] in
            await Orphans.cleanUp()
            while let self {
                await self.refreshDevices()
                try? await Task.sleep(for: .seconds(NSApp?.isActive == true ? 4 : 15))
            }
        }
    }

    func refreshDevices() async {
        let found = await lister.list()
        if found != devices { devices = found }
        for d in found where d.ready { sessions[d.id]?.resumeIfNeeded() }
        if selection == nil, let first = found.first(where: \.ready) { selection = .device(first.id) }
    }

    private func open() {
        guard case .device(let id) = selection, sessions[id] == nil,
              let d = devices.first(where: { $0.id == id }), d.ready else { return }
        let s = LogSession(device: d)
        sessions[id] = s
        Task { await s.loadAppsAndStart() }
    }

    /// 빌드한 앱의 로그를 연다. iOS는 여기서 앱을 실행해야 println까지 받는다.
    func showLogs(of app: String, on d: Device, launch: Bool, from path: String) {
        let s = sessions[d.id] ?? LogSession(device: d)
        sessions[d.id] = s
        // 빌드하는 동안 다른 화면으로 옮겨 갔다면 그대로 둔다.
        if selection == .repo(path), git(path).tab == .build { selection = .device(d.id) }
        lastBuild[d.id] = path
        Task { await s.show(app: app, launch: launch) }
    }

    /// 로그 화면에서 바로 다시 빌드한다.
    @Published private(set) var lastBuild: [String: String] = [:]
    func rebuild(_ d: Device) {
        guard let path = lastBuild[d.id] else { return }
        let b = build(path)
        git(path).tab = .build
        selection = .repo(path)
        b.deviceID = d.id
        if let c = b.config(for: d) { b.start(c, on: d) }
    }

    func build(_ path: String) -> BuildModel {
        if let b = builds[path] { return b }
        let b = BuildModel(path: path)
        builds[path] = b
        return b
    }

    func git(_ path: String) -> GitModel {
        if let g = gits[path] { return g }
        let g = GitModel(GitRepo(path: path))
        gits[path] = g
        return g
    }

    func addRepos() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = true
        p.message = "저장소 폴더나, 저장소들이 들어 있는 폴더를 고르세요"
        guard p.runModal() == .OK else { return }
        let found = p.urls.flatMap { GitRepo.discover(in: $0.path) }
        if found.isEmpty {
            capture.error = "고른 폴더에서 깃 저장소를 찾지 못했습니다."
            return
        }
        for path in found where !repos.contains(where: { $0.path == path }) { repos.append(GitRepo(path: path)) }
        saveRepos()
        if let first = found.first { selection = .repo(first) }
    }

    func removeRepo(_ r: GitRepo) {
        repos.removeAll { $0 == r }
        if pins.contains(r.path) { togglePin(r) }
        gits[r.path] = nil
        builds[r.path]?.close()
        builds[r.path] = nil
        if selection == .repo(r.path) { selection = nil }
        saveRepos()
    }

    func togglePin(_ r: GitRepo) {
        if pins.contains(r.path) { pins.removeAll { $0 == r.path } } else { pins.append(r.path) }
        savePins()
    }

    func movePins(_ from: IndexSet, _ to: Int) {
        var list = pinned
        list.move(fromOffsets: from, toOffset: to)
        pins = list.map(\.path)
        savePins()
    }

    func moveRepos(_ from: IndexSet, _ to: Int) {
        var list = unpinned
        list.move(fromOffsets: from, toOffset: to)
        // 고정한 것의 자리는 두고 나머지만 새 순서로 채운다.
        var next = list.makeIterator()
        repos = repos.map { pins.contains($0.path) ? $0 : next.next() ?? $0 }
        saveRepos()
    }
    private func savePins() { UserDefaults.standard.set(pins, forKey: "pins") }
    private func saveRepos() { UserDefaults.standard.set(repos.map(\.path), forKey: "repos") }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var capture: CaptureModel

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                Section("기기") {
                    if model.devices.isEmpty { Text("연결된 기기 없음").foregroundStyle(.secondary) }
                    ForEach(model.devices) { d in
                        Label {
                            VStack(alignment: .leading) {
                                Text(d.name)
                                Text(d.ready ? Self.kind(d.platform) : "USB 디버깅 허용 필요").font(.caption2).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: d.platform == .simulator ? "macwindow" : d.platform == .android ? "candybarphone" : "iphone") }
                            .tag(AppModel.Selection.device(d.id))
                    }
                }
                if !model.pinned.isEmpty {
                    Section("고정") {
                        ForEach(model.pinned) { RepoRow(repo: $0, model: model) }.onMove(perform: model.movePins)
                    }
                }
                Section("프로젝트") {
                    ForEach(model.unpinned) { RepoRow(repo: $0, model: model) }.onMove(perform: model.moveRepos)
                    Button { model.addRepos() } label: { Label("폴더 추가…", systemImage: "plus") }.buttonStyle(.borderless)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: { detail }
        .overlay(alignment: .top) {
            if let b = capture.busy {
                HStack { ProgressView().controlSize(.small); Text(b) }
                    .padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial, in: Capsule()).padding(.top, 8)
            }
        }
        .sheet(item: $capture.result) { CaptureSheet(result: $0) }
        .alert("확인해 주세요", isPresented: Binding(get: { capture.error != nil }, set: { if !$0 { capture.error = nil } })) {
            Button("확인") {}
        } message: { Text(capture.error ?? "") }
    }

    @ViewBuilder private var detail: some View {
        switch model.selection {
        case .device(let id):
            if let s = model.sessions[id] { LogView(session: s, capture: capture, app: model).id(id) }
            else { ContentUnavailableView("기기에서 USB 디버깅을 허용한 뒤 다시 골라 주세요", systemImage: "cable.connector") }
        case .repo(let path): GitView(model: model.git(path), app: model).id(path)
        case nil:
            ContentUnavailableView("왼쪽에서 기기나 프로젝트를 고르세요", systemImage: "sidebar.left",
                description: Text("안드로이드는 USB 디버깅을 켜고, iPhone은 USB로 연결하세요.\n프로젝트는 '폴더 추가…'로 넣습니다."))
        }
    }

    static func kind(_ p: Platform) -> String {
        switch p { case .android: return "Android"; case .iphone: return "iPhone · USB"; case .simulator: return "iOS 시뮬레이터" }
    }
}

private struct RepoRow: View {
    let repo: GitRepo
    @ObservedObject var model: AppModel
    @State private var hover = false

    var body: some View {
        let pinned = model.pins.contains(repo.path)
        HStack {
            Label(repo.name, systemImage: "folder").lineLimit(1)
            Spacer(minLength: 4)
            BuildBadge(model: model.build(repo.path))
            // 긴 이름이 잘리지 않게 필요할 때만 보인다.
            if pinned || hover || model.selection == .repo(repo.path) {
                Button { model.togglePin(repo) } label: { Image(systemName: pinned ? "pin.fill" : "pin").font(.caption).frame(width: 18, height: 18).contentShape(Rectangle()) }
                    .buttonStyle(.borderless)
                    .help(pinned ? "고정 풀기" : "위에 고정")
                    .accessibilityLabel("\(repo.name) \(pinned ? "고정 풀기" : "고정")")
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .tag(AppModel.Selection.repo(repo.path))
        .help(repo.path)
        .contextMenu {
            Button(pinned ? "고정 풀기" : "위에 고정") { model.togglePin(repo) }
            Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: repo.path)]) }
            Button("목록에서 빼기") { model.removeRepo(repo) }
        }
    }
}
