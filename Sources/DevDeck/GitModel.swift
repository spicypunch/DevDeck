import DevDeckCore
import SwiftUI

@MainActor
final class GitModel: ObservableObject {
    enum Tab: String, CaseIterable { case changes = "변경", history = "기록", branches = "브랜치", stash = "임시 보관", build = "빌드" }
    let repo: GitRepo
    /// 기기 로그를 보고 돌아와도 보던 탭이 남는다.
    @Published var tab = Tab.changes
    @Published private(set) var status = RepoStatus()
    @Published private(set) var loaded = false
    @Published private(set) var branches: [Branch] = []
    @Published private(set) var commits: [Commit] = []
    @Published private(set) var stashes: [Stash] = []
    @Published private(set) var busy: String?
    @Published private(set) var output = ""
    @Published private(set) var failed = false
    @Published var selectedFile: String? { didSet { if selectedFile != oldValue { loadDiff() } } }
    @Published private(set) var fileDiff = ""
    @Published var selectedCommit: Commit? { didSet { if selectedCommit != oldValue { loadCommit() } } }
    @Published private(set) var commitDiff = ""
    @Published var message = ""
    @Published var amend = false
    private var draft = ""
    private var historyRef = ""
    private var refreshing = false
    private var refreshAgain = false

    init(_ repo: GitRepo) { self.repo = repo }

    func refresh(full: Bool = false) async {
        // 이미 읽는 중이면 방금 끝난 작업이 빠질 수 있어 한 번 더 읽는다.
        guard !refreshing else { refreshAgain = refreshAgain || full; return }
        refreshing = true
        defer {
            refreshing = false
            if refreshAgain { refreshAgain = false; Task { await refresh(full: true) } }
        }
        do {
            let s = try await repo.status()
            let changed = s != status
            // 터미널이나 다른 도구가 커밋·체크아웃한 것도 따라간다.
            let head = await repo.git(["rev-parse", "HEAD"]).text + s.branch
            if full || changed || head != historyRef {
                historyRef = head
                async let b = repo.branches()
                async let c = repo.log()
                async let st = repo.stashes()
                let (newBranches, newCommits, newStashes) = await (b, c, st)
                // 브랜치 이름과 목록이 따로 바뀌어 보이지 않게 한꺼번에 넣는다.
                (branches, commits, stashes) = (newBranches, newCommits, newStashes)
                if changed { status = s }
            }
            loaded = true
            if let f = selectedFile, !s.files.contains(where: { $0.path == f }) { selectedFile = nil }
            else if selectedFile != nil { loadDiff() }
        } catch {
            output = error.localizedDescription
            failed = true
        }
    }

    private func loadDiff() {
        guard let path = selectedFile, let f = status.files.first(where: { $0.path == path }) else { fileDiff = ""; return }
        Task {
            let d = await repo.diff(f)
            if selectedFile == path, d != fileDiff { fileDiff = d }
        }
    }

    private func loadCommit() {
        guard let c = selectedCommit else { commitDiff = ""; return }
        Task {
            let d = await repo.show(c)
            if selectedCommit == c { commitDiff = d }
        }
    }

    @discardableResult
    func run(_ title: String, _ work: @escaping () async throws -> String?) async -> Bool {
        guard busy == nil else { return false }
        busy = title
        var ok = true
        var result = output
        do {
            let text = try await work()
            result = text.map { $0.isEmpty ? "\(title) 완료" : "\(title) 완료\n\($0)" } ?? output
        } catch {
            ok = false
            result = "\(title) 실패\n\(error.localizedDescription)"
        }
        // 목록이 새로 고쳐진 뒤에 결과를 알린다.
        await refresh(full: true)
        busy = nil
        failed = !ok
        output = result
        if !ok, !status.conflicts.isEmpty {
            output = "\(title) 중 충돌이 났습니다. 파일을 골라 해결한 뒤 '이어서 완료'를 누르세요."
        } else if ok {
            // 잘 끝난 알림은 잠시 뒤 스스로 사라진다.
            let shown = output
            Task { try? await Task.sleep(for: .seconds(6)); if output == shown, !failed { output = "" } }
        }
        return ok
    }

    func act(_ title: String, _ work: @escaping () async throws -> String?) { Task { await run(title, work) } }

    func toggleStage(_ files: [FileChange], on: Bool) {
        act("선택 변경") { [repo] in
            if on { try await repo.stage(files) } else { try await repo.unstage(files) }
            return nil
        }
    }

    func setAmend(_ on: Bool) {
        amend = on
        if on {
            draft = message
            Task { let m = await repo.lastMessage(); if amend { message = m } }
        } else { message = draft }
    }

    /// 이미 푸시한 커밋을 고치면 원격과 갈라진다.
    var amendsPushed: Bool { amend && status.upstream != nil && status.ahead == 0 }

    var canCommit: Bool {
        busy == nil && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && status.conflicts.isEmpty
            && (amend || status.operation == "merge" || status.files.contains { $0.stage != .none })
    }

    func commit(push: Bool) {
        let text = message, amending = amend
        Task {
            guard await run("커밋", { [repo] in try await repo.commit(text, amend: amending); return "" }) else { return }
            message = ""; draft = ""; amend = false
            if push { await self.push() }
        }
    }

    func push() async { let s = status; await run("푸시") { [repo] in try await repo.push(s) } }
    func clearOutput() { output = "" }
}
