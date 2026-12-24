import DevDeckCore
import SwiftUI

struct BuildView: View {
    @ObservedObject var model: BuildModel
    @ObservedObject var app: AppModel
    @State private var confirmGradle = false
    @State private var copied = false

    private var device: Device? { model.device(app.devices) }
    private var config: BuildConfig? { model.config(for: device) }

    var body: some View {
        VStack(spacing: 0) {
            if model.scanned, model.configs.isEmpty {
                ContentUnavailableView("실행할 앱을 찾지 못했습니다", systemImage: "hammer",
                    description: Text("안드로이드(gradlew), 플러터(pubspec.yaml), Xcode 프로젝트의 실행 구성을 읽습니다."))
                    .frame(maxHeight: .infinity)
            } else {
                controls
                Divider()
                ConsoleView(buffer: model.console).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay {
                        if model.console.file == nil {
                            ContentUnavailableView("실행을 누르면 빌드 과정이 여기에 나옵니다", systemImage: "hammer").allowsHitTesting(false)
                        }
                    }
                Divider()
                footer
            }
        }
        .task { await model.scan() }
        .confirmationDialog("Gradle을 끌까요?", isPresented: $confirmGradle) {
            Button("끄기") { model.stopGradle() }
        } message: {
            Text("Gradle이 쓰던 메모리를 비웁니다. 안드로이드 스튜디오나 터미널에서 돌고 있는 같은 버전의 Gradle 빌드도 함께 멈춥니다.")
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Picker("", selection: Binding(get: { device?.id ?? "" }, set: { model.deviceID = $0 })) {
                if device == nil { Text("연결된 기기 없음").tag("") }
                ForEach(model.usable(app.devices)) { Text($0.name).tag($0.id) }
            }
            .labelsHidden().fixedSize().help("실행할 기기")
            Picker("", selection: Binding(get: { config?.id ?? "" }, set: { if let device { model.choose($0, for: device) } })) {
                if config == nil { Text("빌드 종류").tag("") }
                ForEach(model.configs(for: device)) { Text($0.name).tag($0.id) }
            }
            .labelsHidden().fixedSize().help("빌드 종류 (안드로이드 스튜디오·Xcode의 실행 구성)")
            if config?.isFlutter == true {
                Picker("", selection: $model.mode) { ForEach(BuildModel.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().frame(width: 90).help("플러터 빌드 모드")
            }
            if model.phase == .idle {
                Button { if let config, let device { model.start(config, on: device) } } label: { Label("실행", systemImage: "play.fill") }
                    .keyboardShortcut("r").disabled(config == nil || device == nil || model.searching)
                    .help("빌드해서 기기에 설치하고 실행 (⌘R)")
            } else {
                if model.phase == .running {
                    Button { model.reload(full: false) } label: { Label("핫 리로드", systemImage: "bolt.fill") }
                        .keyboardShortcut("r").disabled(model.reloading).help("고친 코드를 바로 반영 (⌘R)")
                    Button { model.reload(full: true) } label: { Label("핫 리스타트", systemImage: "arrow.clockwise") }
                        .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.reloading).help("앱 상태를 비우고 다시 시작 (⇧⌘R)")
                }
                Button { model.stop() } label: { Label("중지", systemImage: "stop.fill") }.keyboardShortcut(".").help("중지 (⌘.)")
            }
            Spacer()
            if model.searching { ProgressView().controlSize(.small) }
            Menu {
                Button("목록 새로고침") { Task { await model.scan() } }
                Button("안드로이드 빌드 종류 모두 불러오기") { model.loadAllVariants() }.disabled(!model.configs.contains { if case .gradle = $0.kind { return true }; return false })
                Divider()
                Button("Gradle 끄기 (메모리 비우기)…") { confirmGradle = true }.disabled(!model.hasGradle)
            } label: { Image(systemName: "ellipsis.circle") }
                .menuIndicator(.hidden).fixedSize().disabled(model.phase != .idle || model.searching).help("더 보기")
        }
        .labelStyle(.titleAndIcon).padding(8)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            switch model.phase {
            case .building(let title):
                ProgressView().controlSize(.mini)
                TimelineView(.periodic(from: model.since, by: 1)) { t in
                    let s = max(0, Int(t.date.timeIntervalSince(model.since)))
                    Text("\(title) · \(s / 60):\(String(format: "%02d", s % 60))").monospacedDigit()
                }
            case .running:
                Circle().fill(.green).frame(width: 7, height: 7)
                Text("앱 실행 중")
            case .idle:
                if model.searching { Text("Gradle에서 빌드 종류를 읽는 중") }
                else if let r = model.result {
                    Image(systemName: r.ok ? "checkmark.circle" : "xmark.octagon.fill").foregroundStyle(r.ok ? .green : .red)
                    Text(r.text).lineLimit(2).textSelection(.enabled)
                }
            }
            Spacer()
            if model.result?.ok == false, model.phase == .idle, model.console.file != nil {
                Button(copied ? "복사됨" : "오류 복사") {
                    Clipboard.copy(BuildLine.errors(in: model.console.lines))
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                }
                .controlSize(.small).help("오류 부분만 복사합니다. AI에게 붙여 넣기 좋습니다")
            }
            if let f = model.console.file {
                Button("전체 로그 파일") { NSWorkspace.shared.activateFileViewerSelecting([f]) }.buttonStyle(.link)
            }
        }
        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 5)
    }
}

/// 목록에서 어느 프로젝트가 빌드 중인지 보여 준다.
struct BuildBadge: View {
    @ObservedObject var model: BuildModel
    var body: some View {
        switch model.phase {
        case .building: ProgressView().controlSize(.mini)
        case .running: Circle().fill(.green).frame(width: 7, height: 7).help("앱 실행 중")
        case .idle: if model.result?.ok == false { Circle().fill(.red).frame(width: 7, height: 7).help("빌드 실패") }
        }
    }
}

struct ConsoleView: NSViewRepresentable {
    let buffer: ConsoleBuffer

    func makeCoordinator() -> Coordinator { Coordinator(buffer) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let v = scroll.documentView as! NSTextView
        v.isEditable = false
        v.isRichText = false
        v.usesFindBar = true
        v.textContainerInset = NSSize(width: 6, height: 6)
        context.coordinator.start(scroll)
        return scroll
    }
    func updateNSView(_ v: NSScrollView, context: Context) {}
    static func dismantleNSView(_ v: NSScrollView, coordinator: Coordinator) { coordinator.timer?.invalidate() }

    @MainActor
    final class Coordinator {
        let buffer: ConsoleBuffer
        var timer: Timer?
        private weak var scroll: NSScrollView?
        private let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        init(_ b: ConsoleBuffer) { buffer = b }

        func start(_ s: NSScrollView) {
            scroll = s
            buffer.rewind()
            timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.flush() } }
        }

        private func flush() {
            guard let scroll, let v = scroll.documentView as? NSTextView, let store = v.textStorage else { return }
            let (lines, clear) = buffer.take()
            guard clear || !lines.isEmpty else { return }
            let clip = scroll.contentView.bounds
            let atEnd = clear || clip.maxY >= v.frame.height - 40
            let out = NSMutableAttributedString()
            for l in lines {
                var color = NSColor.labelColor
                switch BuildLine.severity(l) {
                case .error: color = .systemRed
                case .warning: color = .systemOrange
                case .success: color = .systemGreen
                case .normal:
                    if l.hasPrefix("✓") { color = .systemGreen } else if l.hasPrefix("✗") { color = .systemRed }
                    else if l.hasPrefix("> Task") { color = .secondaryLabelColor }
                }
                out.append(NSAttributedString(string: l + "\n", attributes: [.font: font, .foregroundColor: color]))
            }
            store.beginEditing()
            if clear { store.setAttributedString(out) } else { store.append(out) }
            // 너무 길어지면 앞을 잘라 가볍게 둔다. 전체는 파일에 있다.
            if store.length > 3_000_000 { store.deleteCharacters(in: (store.string as NSString).lineRange(for: NSRange(location: 0, length: store.length - 2_000_000))) }
            store.endEditing()
            if atEnd { v.scrollToEndOfDocument(nil) }
        }
    }
}
