import Foundation

public struct FileChange: Identifiable, Hashable, Sendable {
    public var path: String
    public var original: String?
    public var index: Character
    public var work: Character
    public var conflicted = false
    public var untracked = false
    public var id: String { path }

    public enum Stage: Sendable { case none, partial, full }
    public var stage: Stage {
        if untracked || conflicted || index == "." { return .none }
        return work == "." ? .full : .partial
    }
    public var label: String {
        if conflicted { return "충돌" }
        if untracked { return "새 파일" }
        switch index != "." ? index : work {
        case "A": return "추가"
        case "D": return "삭제"
        case "R": return "이름 변경"
        case "C": return "복사"
        default: return "수정"
        }
    }
}

public struct RepoStatus: Equatable, Sendable {
    public var branch = ""
    public var upstream: String?
    public var ahead = 0, behind = 0
    public var files: [FileChange] = []
    /// 진행 중인 작업 (merge / rebase / cherry-pick / revert)
    public var operation: String?
    public init() {}
    public var detached: Bool { branch == "(detached)" }
    public var conflicts: [FileChange] { files.filter(\.conflicted) }

    public static func parse(_ data: Data) -> RepoStatus {
        var s = RepoStatus()
        var it = data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }.makeIterator()
        while let t = it.next() {
            if t.hasPrefix("# branch.head ") { s.branch = String(t.dropFirst(14)) }
            else if t.hasPrefix("# branch.upstream ") { s.upstream = String(t.dropFirst(18)) }
            else if t.hasPrefix("# branch.ab ") {
                let p = t.split(separator: " ")
                if p.count == 4 { s.ahead = Int(p[2].dropFirst()) ?? 0; s.behind = Int(p[3].dropFirst()) ?? 0 }
            } else if t.hasPrefix("? ") {
                s.files.append(FileChange(path: String(t.dropFirst(2)), index: ".", work: "?", untracked: true))
            } else if let kind = t.first, "12u".contains(kind) {
                let fields = kind == "1" ? 8 : kind == "2" ? 9 : 10
                let p = t.split(separator: " ", maxSplits: fields, omittingEmptySubsequences: false)
                guard p.count == fields + 1, p[1].count == 2 else { continue }
                s.files.append(FileChange(path: String(p[fields]), original: kind == "2" ? it.next() : nil,
                                          index: p[1].first!, work: p[1].last!, conflicted: kind == "u"))
            }
        }
        s.files.sort { ($0.conflicted ? 0 : 1, $0.path) < ($1.conflicted ? 0 : 1, $1.path) }
        return s
    }
}

public struct Branch: Identifiable, Hashable, Sendable {
    public var name: String
    public var remote: Bool
    public var current: Bool
    public var upstream: String
    public var track: String
    public var date: String
    public var subject: String
    public var id: String { (remote ? "r/" : "l/") + name }
}

public struct Commit: Identifiable, Hashable, Sendable {
    public var id: String
    public var short: String
    public var refs: String
    public var author: String
    public var date: String
    public var subject: String
    public var parents: Int
}

public struct Stash: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
}

public struct GitRepo: Identifiable, Hashable, Sendable {
    public let path: String
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public init(path: String) { self.path = path }

    @discardableResult
    public func git(_ args: [String], input: String? = nil, env: [String: String] = [:], timeout: TimeInterval = 120) async -> ProcResult {
        await Proc.run(Tools.git, ["-c", "core.quotepath=false", "-c", "color.ui=false"] + args, cwd: path, input: input,
                       env: env.merging(["GIT_EDITOR": "true"]) { $1 }, timeout: timeout)
    }

    @discardableResult
    public func check(_ args: [String], input: String? = nil, timeout: TimeInterval = 120) async throws -> String {
        let r = await git(args, input: input, timeout: timeout)
        guard r.ok else { throw AppError(r.message.isEmpty ? "git \(args.first ?? "") 실패" : r.message) }
        return r.message
    }

    public static func isRepo(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path + "/.git") }

    /// 폴더 자체가 저장소면 그것만, 아니면 바로 아래 저장소들을 찾는다.
    public static func discover(in folder: String) -> [String] {
        if isRepo(folder) { return [folder] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.sorted().map { folder + "/" + $0 }.filter(isRepo)
    }

    // MARK: 읽기

    public func status() async throws -> RepoStatus {
        // 다른 도구(Claude 등)의 깃 작업과 잠금이 부딪히지 않게 한다.
        let r = await git(["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"], env: ["GIT_OPTIONAL_LOCKS": "0"])
        guard r.ok else { throw AppError(r.message) }
        var s = RepoStatus.parse(r.data)
        let dir = await git(["rev-parse", "--absolute-git-dir"]).text.trimmingCharacters(in: .whitespacesAndNewlines)
        for (file, op) in [("MERGE_HEAD", "merge"), ("rebase-merge", "rebase"), ("rebase-apply", "rebase"),
                           ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert")]
        where FileManager.default.fileExists(atPath: dir + "/" + file) { s.operation = op; break }
        return s
    }

    public func diff(_ f: FileChange) async -> String {
        if f.untracked { return await git(["diff", "--no-index", "--", "/dev/null", f.path]).text }
        if f.conflicted { return await git(["diff", "--", f.path]).text }
        let r = await git(["diff", "HEAD", "-M", "--"] + [f.original, f.path].compactMap { $0 })
        // 첫 커밋 전에는 HEAD가 없다.
        return r.ok ? r.text : await git(["diff", "--cached", "--", f.path]).text
    }

    public func branches() async -> [Branch] {
        let fmt = ["%(refname)", "%(HEAD)", "%(upstream:short)", "%(upstream:track,nobracket)",
                   "%(committerdate:format:%m-%d %H:%M)", "%(symref)", "%(subject)"].joined(separator: "%00")
        return await git(["for-each-ref", "--sort=-committerdate", "--format=" + fmt, "refs/heads", "refs/remotes"])
            .text.split(separator: "\n").compactMap { line in
                let p = line.split(separator: "\0", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
                guard p.count == 7, p[5].isEmpty else { return nil }
                let remote = p[0].hasPrefix("refs/remotes/")
                return Branch(name: String(p[0].dropFirst(remote ? 13 : 11)), remote: remote, current: p[1] == "*",
                              upstream: p[2], track: p[3], date: p[4], subject: p[6])
            }
    }

    public func log(_ ref: String? = nil, limit: Int = 300) async -> [Commit] {
        let fmt = "%H%x00%h%x00%D%x00%an%x00%ad%x00%P%x00%s"
        return await git(["log", "-n", "\(limit)", "--date=format:%Y-%m-%d %H:%M", "--format=" + fmt] + (ref.map { [$0] } ?? []) + ["--"])
            .text.split(separator: "\n").compactMap { line in
                let p = line.split(separator: "\0", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
                guard p.count == 7 else { return nil }
                return Commit(id: p[0], short: p[1], refs: p[2], author: p[3], date: p[4], subject: p[6],
                              parents: p[5].split(separator: " ").count)
            }
    }

    public func show(_ c: Commit) async -> String {
        // 머지 커밋은 첫 번째 부모와 비교해 실제로 들어온 변경을 보여 준다.
        await git(["show", "--stat", "--patch", "--format=%B", "--date=iso"] + (c.parents > 1 ? ["-m", "--first-parent"] : []) + [c.id]).text
    }

    public func stashes() async -> [Stash] {
        await git(["stash", "list", "--format=%gd%x00%s"]).text.split(separator: "\n").compactMap {
            let p = $0.split(separator: "\0").map(String.init)
            return p.count == 2 ? Stash(id: p[0], title: p[1]) : nil
        }
    }

    public func remotes() async -> [String] {
        await git(["remote"]).text.split(separator: "\n").map(String.init)
    }

    // MARK: 바꾸기

    public func stage(_ f: [FileChange]) async throws {
        try await check(["add", "-A", "--"] + f.map(\.path))
    }

    public func unstage(_ f: [FileChange]) async throws {
        let paths = f.flatMap { [$0.original, $0.path].compactMap { $0 } }
        if await git(["rev-parse", "--verify", "-q", "HEAD"]).ok {
            try await check(["reset", "-q", "HEAD", "--"] + paths)
        } else {
            try await check(["rm", "--cached", "-q", "--"] + paths)
        }
    }

    /// 변경을 되돌린다. 지금 내용은 휴지통에 남겨 실수했을 때 되살릴 수 있게 한다.
    public func discard(_ f: FileChange) async throws {
        let url = URL(fileURLWithPath: path).appendingPathComponent(f.path)
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if isDir.boolValue { throw AppError("폴더(서브모듈)는 여기서 되돌릴 수 없습니다.") }
        if exists { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        if f.untracked { return }
        let inHead = await git(["cat-file", "-e", "HEAD:" + f.path]).ok
        if inHead {
            try await check(["restore", "--source=HEAD", "--staged", "--worktree", "--", f.path])
        } else {
            try await check(["rm", "--cached", "-q", "-f", "--ignore-unmatch", "--", f.path])
        }
        if f.index == "R", let o = f.original {
            try await check(["restore", "--source=HEAD", "--staged", "--worktree", "--", o])
        }
    }

    public func commit(_ message: String, amend: Bool) async throws {
        try await check(["commit", "-F", "-"] + (amend ? ["--amend"] : []), input: message, timeout: 600)
    }

    public func lastMessage() async -> String {
        await git(["log", "-1", "--format=%B"]).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func fetch() async throws -> String { try await check(["fetch", "--all", "--prune"], timeout: 300) }

    public enum PullMode: Sendable { case fastForward, merge, rebase }
    public func pull(_ mode: PullMode) async throws -> String {
        try await check(["pull"] + (mode == .fastForward ? ["--ff-only"] : mode == .merge ? ["--no-rebase", "--no-edit"] : ["--rebase"]), timeout: 300)
    }

    public func push(_ s: RepoStatus) async throws -> String {
        if s.detached { throw AppError("브랜치가 아닌 커밋을 보고 있어 푸시할 수 없습니다.") }
        if s.upstream != nil { return try await check(["push"], timeout: 600) }
        let names = await remotes()
        guard let remote = names.contains("origin") ? "origin" : names.first else { throw AppError("원격 저장소가 없습니다.") }
        return try await check(["push", "-u", remote, s.branch], timeout: 600)
    }

    public func checkout(_ b: Branch) async throws -> String {
        guard b.remote else { return try await check(["switch", b.name]) }
        let local = b.name.split(separator: "/", maxSplits: 1).last.map(String.init) ?? b.name
        if await git(["rev-parse", "--verify", "-q", "refs/heads/" + local]).ok { return try await check(["switch", local]) }
        return try await check(["switch", "-c", local, "--track", b.name])
    }

    public func createBranch(_ name: String, from: String?) async throws -> String {
        try await check(["switch", "-c", name] + (from.map { ["--no-track", $0] } ?? []))
    }

    public func merge(_ b: Branch) async throws -> String { try await check(["merge", "--no-edit", b.name]) }
    /// 머지되지 않은 브랜치는 깃이 거부한다(-d). 강제 삭제는 두지 않는다.
    public func deleteBranch(_ b: Branch) async throws -> String { try await check(["branch", "-d", b.name]) }
    public func revert(_ c: Commit) async throws -> String { try await check(["revert", "--no-edit", c.id]) }

    public func abort(_ op: String) async throws { try await check([op, "--abort"]) }
    public func continueOperation(_ op: String) async throws { try await check([op, "--continue"], timeout: 600) }

    public func resolve(_ f: FileChange, ours: Bool) async throws {
        // 한쪽에서 지운 파일은 그쪽 버전이 없으므로 삭제로 해결한다.
        let hasSide = await git(["cat-file", "-e", ":\(ours ? 2 : 3):" + f.path]).ok
        if hasSide {
            try await check(["checkout", ours ? "--ours" : "--theirs", "--", f.path])
            try await check(["add", "--", f.path])
        } else {
            try await check(["rm", "-q", "-f", "--", f.path])
        }
    }

    /// 충돌 표시가 남은 채로 커밋되는 실수를 막는다.
    public func markResolved(_ f: FileChange) async throws {
        let text = (try? String(contentsOfFile: path + "/" + f.path, encoding: .utf8)) ?? ""
        let marks = text.split(separator: "\n").contains { $0.hasPrefix("<<<<<<< ") || $0.hasPrefix(">>>>>>> ") }
        if marks { throw AppError("파일에 충돌 표시(<<<<<<<, >>>>>>>)가 남아 있습니다. 지우고 저장한 뒤 다시 눌러 주세요.") }
        try await stage([f])
    }

    public func stashPush(_ message: String) async throws {
        try await check(["stash", "push", "--include-untracked"] + (message.isEmpty ? [] : ["-m", message]))
    }
    public func stashPop(_ s: Stash) async throws -> String { try await check(["stash", "pop", s.id]) }
}
