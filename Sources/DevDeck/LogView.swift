import DevDeckCore
import SwiftUI

struct LogView: View {
    @ObservedObject var session: LogSession
    @ObservedObject var capture: CaptureModel
    @ObservedObject var app: AppModel
    @State private var confirmLaunch = false
    @FocusState private var searching: Bool

    private var isApple: Bool { session.device.platform != .android }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            VSplitView {
                LogTable(session: session).id(ObjectIdentifier(session)).frame(minHeight: 120, maxHeight: .infinity)
                    .overlay {
                        if session.shownCount == 0, session.totalCount > 0, !session.query.isEmpty || session.level > .verbose {
                            ContentUnavailableView("조건에 맞는 로그가 없습니다", systemImage: "magnifyingglass").allowsHitTesting(false)
                        } else if session.shownCount == 0, isApple, session.running, !session.consoleMode, session.app != nil {
                            ContentUnavailableView("앱 로그를 기다리는 중", systemImage: "text.alignleft",
                                description: Text("println 로그는 위의 '앱 실행 + println'을 눌러야 보입니다."))
                                .allowsHitTesting(false)
                        }
                    }
                if let e = session.selected { detail(e) }
            }
            Divider()
            footer
        }
        .toolbar { toolbar }
        .navigationTitle(session.device.name)
        .confirmationDialog("\(session.app?.name ?? "") 앱을 다시 실행할까요?", isPresented: $confirmLaunch) {
            Button("다시 실행") { session.start(console: true) }
        } message: {
            Text("println 로그는 여기서 앱을 실행해야 보입니다. 켜져 있던 앱은 종료됩니다.")
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Picker("", selection: Binding(get: { session.app }, set: { session.select($0) })) {
                Text("모든 앱").tag(InstalledApp?.none)
                ForEach(session.apps) { a in
                    Text(a.name == a.id ? a.id : "\(a.name) (\(a.id))").tag(Optional(a))
                }
            }
            .labelsHidden().frame(maxWidth: 230, alignment: .leading)
            .help("로그를 볼 앱")
            if session.loadingApps {
                ProgressView().controlSize(.small)
            } else {
                Button { Task { await session.reloadApps() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("앱 목록 새로고침")
            }
            if isApple {
                Button { confirmLaunch = true } label: {
                    Label(session.consoleMode ? "println 연결됨" : "앱 실행 + println", systemImage: "play.fill")
                }
                .disabled(session.app == nil)
                .tint(session.consoleMode ? .green : nil)
                .help("앱을 새로 실행해 println 로그까지 봅니다")
            }
            Picker("", selection: $session.level) {
                ForEach(LogLevel.allCases, id: \.self) { Text($0.title + ($0 == .fatal ? "" : " 이상")).tag($0) }
            }
            .labelsHidden().frame(width: 125).help("이 레벨부터 표시")
            TextField("검색  (-제외할말  tag:태그)", text: $session.query)
                .textFieldStyle(.roundedBorder).focused($searching)
            Button("") { searching = true }.keyboardShortcut("f").frame(width: 0).opacity(0).accessibilityHidden(true)
            if isApple { Toggle("애플 로그 숨기기", isOn: $session.hideSystem).fixedSize() }
        }
        .padding(8)
    }

    private func detail(_ e: LogEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(e.time)   \(e.level.title)   \(e.tag)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("내용 복사") { Clipboard.copy(e.message) }.controlSize(.small)
                Button { session.selected = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).accessibilityLabel("상세 닫기")
            }
            ScrollView {
                Text(e.message).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(8).frame(minHeight: 70, idealHeight: 120, maxHeight: 400)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Circle().fill(session.running ? (session.paused ? .orange : .green) : .gray).frame(width: 7, height: 7)
            Text(session.note.isEmpty ? (session.paused ? "일시정지" : session.running ? "수신 중" : "멈춤") : session.note)
            Spacer()
            Text("\(session.shownCount.formatted()) / \(session.totalCount.formatted())줄").monospacedDigit()
            Button("전체 로그 파일") { NSWorkspace.shared.activateFileViewerSelecting([session.file]) }
                .buttonStyle(.link).help("화면에서 밀려난 줄까지 담긴 파일 (3일 보관)")
        }
        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 5)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            if let path = app.lastBuild[session.device.id] {
                Button { app.rebuild(session.device) } label: { Label("다시 빌드", systemImage: "hammer") }
                    .keyboardShortcut("r").help("\((path as NSString).lastPathComponent) 다시 빌드해서 실행 (⌘R)")
            }
        }
        ToolbarItemGroup {
            Button { session.paused.toggle() } label: {
                Label(session.paused ? "이어 보기" : "일시정지", systemImage: session.paused ? "play" : "pause")
            }.help(session.paused ? "이어 보기" : "일시정지")
            Button { session.clear() } label: { Label("지우기", systemImage: "trash") }
                .keyboardShortcut("k").help("화면의 로그 지우기 (⌘K)")
            Toggle(isOn: $session.follow) { Label("맨 아래 따라가기", systemImage: "arrow.down.to.line") }.help("맨 아래 따라가기")
            Button { export() } label: { Label("로그 저장", systemImage: "square.and.arrow.down") }.help("보이는 로그를 파일로 저장")
        }
        ToolbarItemGroup {
            Button { capture.screenshot(session.device) } label: { Label("캡처", systemImage: "camera") }
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(capture.busy != nil)
                .help("화면 캡처 (⇧⌘S)")
            Button { capture.toggleRecording(session.device) } label: {
                if let r = capture.recording {
                    TimelineView(.periodic(from: r.since, by: 1)) { t in
                        let s = max(0, Int(t.date.timeIntervalSince(r.since)))
                        Label(String(format: "%d:%02d", s / 60, s % 60), systemImage: "stop.circle.fill")
                            .labelStyle(.titleAndIcon).foregroundStyle(.red).monospacedDigit()
                    }
                } else { Label("녹화", systemImage: "record.circle") }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(capture.busy != nil)
            .help(capture.recording == nil ? "화면 녹화 (⇧⌘R)" : "\(capture.recording!.device.name) 녹화 끝내기")
        }
    }

    private func export() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(session.device.name)-log.txt"
        if p.runModal() == .OK, let url = p.url {
            do { try session.exportText.write(to: url, atomically: true, encoding: .utf8) }
            catch { NSAlert(error: error).runModal() }
        }
    }
}
