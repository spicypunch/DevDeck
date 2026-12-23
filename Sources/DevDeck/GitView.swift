import DevDeckCore
import SwiftUI

struct GitView: View {
    @ObservedObject var model: GitModel
    private enum Tab: String, CaseIterable { case changes = "변경", history = "기록", branches = "브랜치", stash = "임시 보관" }
    @State private var tab = Tab.changes
    @State private var ask: Ask?
    @State private var naming: Naming?
    @State private var name = ""
    @State private var search = ""

    struct Ask: Identifiable {
        let id = UUID()
        let title: String, message: String, button: String
        var destructive = false
        let action: () -> Void
    }
    enum Naming: Identifiable {
        case branch(from: String?), stash
        var id: String { if case .branch(let f) = self { return "b" + (f ?? "") }; return "s" }
    }

    private var repo: GitRepo { model.repo }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let op = model.status.operation { operationBar(op); Divider() }
            Group {
                switch tab {
                case .changes: changes
                case .history: history
                case .branches: branches
                case .stash: stashes
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !model.output.isEmpty { Divider(); outputBar }
        }
        .navigationTitle(repo.name)
        .task(id: repo.path) {
            await model.refresh(full: true)
            // Claude가 파일을 고치는 동안 목록이 따라오게 한다. 앱이 뒤에 있으면 쉰다.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                if NSApp.isActive, model.busy == nil { await model.refresh() }
            }
        }
        .onChange(of: model.status.conflicts.count) { old, new in if old == 0, new > 0 { tab = .changes } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refresh() }
        }
        .alert(ask?.title ?? "", isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } }), presenting: ask) { a in
            Button(a.button, role: a.destructive ? .destructive : nil, action: a.action)
            Button("취소", role: .cancel) {}
        } message: { Text($0.message) }
        .sheet(item: $naming) { n in nameSheet(n) }
    }

    // MARK: 위쪽

    private var header: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(model.branches.filter { !$0.remote }.prefix(20)) { b in
                    Button { checkout(b) } label: { Text((b.current ? "✓ " : "    ") + b.name) }.disabled(b.current)
                }
                Divider()
                Button("새 브랜치…") { name = ""; naming = .branch(from: nil) }
                Button("모든 브랜치 보기") { tab = .branches }
            } label: { Label(model.status.branch.isEmpty ? "…" : model.status.branch, systemImage: "arrow.triangle.branch") }
                .fixedSize().help("브랜치 바꾸기")
            if model.status.ahead > 0 { Text("↑\(model.status.ahead)").help("푸시할 커밋") }
            if model.status.behind > 0 { Text("↓\(model.status.behind)").help("받을 커밋") }
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { t in
                    Text(t == .changes && !model.status.files.isEmpty ? "변경 \(model.status.files.count)" : t.rawValue).tag(t)
                }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            Spacer()
            if let b = model.busy { ProgressView().controlSize(.small); Text(b).font(.caption).foregroundStyle(.secondary) }
            Button("Fetch") { model.act("Fetch") { try await repo.fetch() } }.help("원격 소식만 가져오기 (git fetch)")
            Menu("Pull") {
                Button("머지로 받기") { model.act("Pull") { try await repo.pull(.merge) } }
                Button("리베이스로 받기") { model.act("Pull") { try await repo.pull(.rebase) } }
            } primaryAction: { model.act("Pull") { try await repo.pull(.fastForward) } }
                .fixedSize().help("기본은 갈라지지 않았을 때만 받습니다")
            Button("Push") { askPush() }.help("원격 저장소에 올리기 (git push)")
        }
        .disabled(model.busy != nil)
        .padding(8)
    }

    private func operationBar(_ op: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(model.status.conflicts.isEmpty ? "\(op) 진행 중 · 충돌 없음" : "\(op) 진행 중 · 충돌 \(model.status.conflicts.count)개")
            Spacer()
            Button("이어서 완료") { model.act(op) { try await repo.continueOperation(op); return "" } }
                .disabled(!model.status.conflicts.isEmpty)
            Button("중단") {
                ask = Ask(title: "진행 중인 \(op) 작업을 중단할까요?", message: "시작하기 전 상태로 돌아가고, 충돌을 해결한 내용은 사라집니다.",
                          button: "중단", destructive: true) { model.act("\(op) 중단") { try await repo.abort(op); return "" } }
            }
        }
        .disabled(model.busy != nil).padding(8).background(Color.orange.opacity(0.12), ignoresSafeAreaEdges: [])
    }

    private var outputBar: some View {
        HStack(alignment: .top) {
            Image(systemName: model.failed ? "xmark.octagon.fill" : "checkmark.circle").foregroundStyle(model.failed ? .red : .green)
            ScrollView {
                Text(model.output).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 90).fixedSize(horizontal: false, vertical: true)
            Button { model.clearOutput() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).accessibilityLabel("결과 닫기")
        }
        .padding(8)
    }

    // MARK: 변경

    private var changes: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    let files = model.status.files.filter { !$0.conflicted }
                    let allOn = !files.isEmpty && files.allSatisfy { $0.stage == .full }
                    Toggle("전체 선택", isOn: Binding(get: { allOn }, set: { model.toggleStage(files, on: $0) }))
                        .disabled(files.isEmpty || model.busy != nil)
                    Spacer()
                    Button { Task { await model.refresh(full: true) } } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless).help("새로고침")
                }
                .padding(8)
                if !model.loaded {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.status.files.isEmpty {
                    ContentUnavailableView("수정된 파일이 없습니다", systemImage: "checkmark.circle").frame(maxHeight: .infinity)
                } else {
                    List(model.status.files, selection: $model.selectedFile) { fileRow($0).tag($0.path) }.listStyle(.inset)
                }
                Divider()
                commitBox
            }
            .frame(minWidth: 280, idealWidth: 360, maxWidth: 560, maxHeight: .infinity)
            VStack(spacing: 0) {
                if let f = model.status.conflicts.first(where: { $0.path == model.selectedFile }) {
                    HStack(spacing: 8) {
                        Text("어느 쪽을 쓸까요?").foregroundStyle(.secondary)
                        conflictButtons(f)
                        Spacer()
                    }
                    .controlSize(.small).disabled(model.busy != nil).padding(8)
                    Divider()
                }
                DiffView(text: model.fileDiff, placeholder: "파일을 고르면 변경 내용이 보입니다")
            }
            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func conflictButtons(_ f: FileChange) -> some View {
        // 리베이스는 가져온 쪽 위에 내 커밋을 다시 얹으므로 양쪽의 뜻이 뒤집힌다.
        let rebase = model.status.operation == "rebase"
        Button(rebase ? "바탕 브랜치 내용" : "현재 브랜치 내용") { model.act("충돌 해결") { try await repo.resolve(f, ours: true); return "" } }
        Button(rebase ? "내 커밋 내용" : "가져온 내용") { model.act("충돌 해결") { try await repo.resolve(f, ours: false); return "" } }
        Button("직접 고쳤음") { model.act("충돌 해결") { try await repo.markResolved(f); return "" } }
            .help("파일을 직접 고친 뒤 해결로 표시합니다")
    }

    private func fileRow(_ f: FileChange) -> some View {
        HStack(spacing: 6) {
            Button { model.toggleStage([f], on: f.stage != .full) } label: {
                Image(systemName: f.stage == .full ? "checkmark.square.fill" : f.stage == .partial ? "minus.square.fill" : "square")
                    .foregroundStyle(f.stage == .none ? Color.secondary : Color.accentColor)
            }
            .buttonStyle(.borderless).disabled(f.conflicted || model.busy != nil)
            .accessibilityLabel(f.stage == .none ? "커밋에 넣기" : "커밋에서 빼기")
            VStack(alignment: .leading, spacing: 1) {
                Text((f.path as NSString).lastPathComponent).lineLimit(1)
                if f.path.contains("/") {
                    Text((f.path as NSString).deletingLastPathComponent).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer(minLength: 4)
            Text(f.label).font(.caption2).foregroundStyle(Self.color(f))
        }
        .help(f.original.map { "\($0) → \(f.path)" } ?? f.path)
        .contextMenu {
            if f.conflicted {
                conflictButtons(f)
                Divider()
            }
            Button("파일 열기") { NSWorkspace.shared.open(url(f)) }
            Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([url(f)]) }
            Button("경로 복사") { Clipboard.copy(f.path) }
            if !f.conflicted {
                Divider()
                Button("변경 되돌리기…", role: .destructive) {
                    ask = Ask(title: "\((f.path as NSString).lastPathComponent)의 변경을 되돌릴까요?",
                              message: "마지막 커밋 상태로 돌아갑니다. 지금 내용은 휴지통에 남겨 둡니다.",
                              button: "되돌리기", destructive: true) { model.act("되돌리기") { try await repo.discard(f); return "" } }
                }
            }
        }
    }

    private func url(_ f: FileChange) -> URL { URL(fileURLWithPath: repo.path).appendingPathComponent(f.path) }

    private static func color(_ f: FileChange) -> Color {
        switch f.label {
        case "충돌", "삭제": return .red
        case "새 파일", "추가": return .green
        default: return .blue
        }
    }

    private var commitBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: $model.message).font(.system(size: 12)).frame(height: 84)
                .overlay(alignment: .topLeading) {
                    if model.message.isEmpty { Text("커밋 메시지").foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false) }
                }
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
                .accessibilityLabel("커밋 메시지")
            HStack {
                Toggle("마지막 커밋 수정", isOn: Binding(get: { model.amend }, set: { model.setAmend($0) })).fixedSize()
                Spacer()
                Button("커밋") {
                    if model.amendsPushed {
                        ask = Ask(title: "이미 푸시한 커밋입니다. 그래도 수정할까요?", message: "수정하면 원격과 갈라져 일반 푸시가 거부됩니다.",
                                  button: "수정", destructive: true) { model.commit(push: false) }
                    } else { model.commit(push: false) }
                }.keyboardShortcut(.return)
                Button("커밋 후 푸시") {
                    ask = Ask(title: "\(model.status.branch)에 커밋하고 푸시할까요?", message: "선택한 파일을 커밋한 뒤 원격 저장소에 올립니다.",
                              button: "커밋 후 푸시") { model.commit(push: true) }
                }.disabled(model.amendsPushed)
            }
            .disabled(!model.canCommit)
        }
        .padding(8)
    }

    // MARK: 기록

    private var history: some View {
        HSplitView {
            List(model.commits, selection: Binding(get: { model.selectedCommit?.id }, set: { id in
                model.selectedCommit = model.commits.first { $0.id == id }
            })) { c in
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.subject).lineLimit(1)
                    if !c.refs.isEmpty { Text(c.refs).font(.caption2).foregroundStyle(.purple).lineLimit(1) }
                    Text("\(c.short) · \(c.author) · \(c.date)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .tag(c.id)
                .contextMenu {
                    Button("커밋 번호 복사") { Clipboard.copy(c.id) }
                    Button("메시지 복사") { Clipboard.copy(c.subject) }
                    Divider()
                    Button("여기서 새 브랜치…") { name = ""; naming = .branch(from: c.id) }
                    if c.parents == 1 {
                        Button("이 커밋을 되돌리는 커밋 만들기…") {
                            ask = Ask(title: "이 커밋을 되돌릴까요?", message: "'\(c.subject)'의 변경을 취소하는 새 커밋을 만듭니다.",
                                      button: "만들기") { model.act("되돌리는 커밋") { try await repo.revert(c) } }
                        }
                    }
                }
            }
            .listStyle(.inset).frame(minWidth: 300, idealWidth: 400, maxWidth: 640, maxHeight: .infinity)
            DiffView(text: model.commitDiff, placeholder: "커밋을 고르면 내용이 보입니다").frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: 브랜치

    private var branches: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("브랜치 검색", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                Spacer()
                Button("새 브랜치…") { name = ""; naming = .branch(from: nil) }
            }
            .padding(8)
            List {
                let list = model.branches.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
                Section("내 컴퓨터") { ForEach(list.filter { !$0.remote }) { branchRow($0) } }
                Section("원격") { ForEach(list.filter(\.remote)) { branchRow($0) } }
            }
            .listStyle(.inset)
        }
    }

    private func branchRow(_ b: Branch) -> some View {
        HStack {
            Image(systemName: b.current ? "checkmark.circle.fill" : b.remote ? "cloud" : "arrow.triangle.branch")
                .foregroundStyle(b.current ? Color.green : Color.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                HStack { Text(b.name).fontWeight(b.current ? .semibold : .regular); Text(Self.track(b.track)).font(.caption).foregroundStyle(.orange) }
                Text("\(b.date) · \(b.subject)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if !b.current {
                Button("체크아웃") { checkout(b) }
                Button("현재 브랜치로 머지…") {
                    ask = Ask(title: "\(b.name) → \(model.status.branch) 머지할까요?", message: "\(b.name)의 커밋을 지금 브랜치에 합칩니다. 푸시는 하지 않습니다.",
                              button: "머지") { model.act("머지") { try await repo.merge(b) } }
                }.disabled(model.status.detached)
            }
        }
        .controlSize(.small).disabled(model.busy != nil)
        .contextMenu {
            Button("이름 복사") { Clipboard.copy(b.name) }
            Button("여기서 새 브랜치…") { name = ""; naming = .branch(from: b.name) }
            if !b.remote, !b.current {
                Divider()
                Button("삭제…", role: .destructive) {
                    ask = Ask(title: "\(b.name) 브랜치를 삭제할까요?", message: "내 컴퓨터의 브랜치만 지웁니다. 머지되지 않은 커밋이 있으면 지우지 않습니다.",
                              button: "삭제", destructive: true) { model.act("브랜치 삭제") { try await repo.deleteBranch(b) } }
                }
            }
        }
    }

    private static func track(_ s: String) -> String {
        s == "gone" ? "원격에서 삭제됨"
            : s.replacingOccurrences(of: "ahead ", with: "↑").replacingOccurrences(of: "behind ", with: "↓").replacingOccurrences(of: ",", with: "")
    }

    private func checkout(_ b: Branch) { model.act("체크아웃") { try await repo.checkout(b) } }

    private func askPush() {
        let s = model.status
        let count = s.upstream == nil ? "원격에 새 브랜치를 만듭니다." : "커밋 \(s.ahead)개를 \(s.upstream!)에 올립니다."
        ask = Ask(title: "\(s.branch) 브랜치를 푸시할까요?", message: count, button: "푸시") { Task { await model.push() } }
    }

    // MARK: 임시 보관

    private var stashes: some View {
        VStack(spacing: 0) {
            HStack {
                Text("커밋하지 않은 변경을 잠시 치워 둡니다 (git stash)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("지금 변경 보관…") { name = ""; naming = .stash }.disabled(model.status.files.isEmpty || model.busy != nil)
            }
            .padding(8)
            if model.stashes.isEmpty {
                ContentUnavailableView("보관한 변경이 없습니다", systemImage: "tray").frame(maxHeight: .infinity)
            } else {
                List(model.stashes) { s in
                    HStack {
                        Text(s.title).lineLimit(1)
                        Spacer()
                        Button("꺼내기") { model.act("꺼내기") { try await repo.stashPop(s) } }.disabled(model.busy != nil)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func nameSheet(_ n: Naming) -> some View {
        var isStash = false
        if case .stash = n { isStash = true }
        return VStack(alignment: .leading, spacing: 12) {
            Text(isStash ? "지금 변경 보관" : "새 브랜치").font(.headline)
            TextField(isStash ? "메모 (선택)" : "브랜치 이름", text: $name).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("취소") { naming = nil }.keyboardShortcut(.cancelAction)
                Button(isStash ? "보관" : "만들고 체크아웃") {
                    let text = name.trimmingCharacters(in: .whitespaces)
                    naming = nil
                    switch n {
                    case .stash: model.act("보관") { try await repo.stashPush(text); return "" }
                    case .branch(let from): model.act("새 브랜치") { try await repo.createBranch(text, from: from) }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isStash && name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 380)
    }
}

struct DiffView: NSViewRepresentable {
    let text: String
    let placeholder: String
    static let maxLines = 6000

    func makeCoordinator() -> Box { Box() }
    final class Box { var shown: String? }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let v = scroll.documentView as! NSTextView
        v.isEditable = false
        v.isRichText = false
        v.usesFindBar = true
        v.textContainerInset = NSSize(width: 6, height: 6)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard context.coordinator.shown != text, let v = scroll.documentView as? NSTextView else { return }
        context.coordinator.shown = text
        v.textStorage?.setAttributedString(render())
        v.scroll(.zero)
    }

    private func render() -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        if text.isEmpty { return NSAttributedString(string: placeholder, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]) }
        let out = NSMutableAttributedString()
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        // 충돌 파일은 앞의 두 칸이 양쪽의 변경 표시다.
        var combined = false
        for l in lines.prefix(Self.maxLines) {
            var a = base
            if l.hasPrefix("+++") || l.hasPrefix("---") || l.hasPrefix("diff ") || l.hasPrefix("index ") { a[.foregroundColor] = NSColor.secondaryLabelColor }
            else if l.hasPrefix("@@") { combined = l.hasPrefix("@@@"); a[.foregroundColor] = NSColor.systemPurple }
            else if combined, ["<<<<<<<", "=======", ">>>>>>>"].contains(String(l.dropFirst(2).prefix(7))) {
                a[.foregroundColor] = NSColor.systemOrange
                a[.backgroundColor] = NSColor.systemOrange.withAlphaComponent(0.15)
            }
            else if combined, l.prefix(2).contains("+") { a[.backgroundColor] = NSColor.systemGreen.withAlphaComponent(0.18) }
            else if combined, l.prefix(2).contains("-") { a[.backgroundColor] = NSColor.systemRed.withAlphaComponent(0.18) }
            else if l.hasPrefix("+") { a[.backgroundColor] = NSColor.systemGreen.withAlphaComponent(0.18) }
            else if l.hasPrefix("-") { a[.backgroundColor] = NSColor.systemRed.withAlphaComponent(0.18) }
            out.append(NSAttributedString(string: l.prefix(2000) + "\n", attributes: a))
        }
        if lines.count > Self.maxLines {
            out.append(NSAttributedString(string: "\n… 너무 길어 앞 \(Self.maxLines)줄만 보여 줍니다.", attributes: base))
        }
        return out
    }
}
