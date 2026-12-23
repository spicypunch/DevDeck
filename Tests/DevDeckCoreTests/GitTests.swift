import XCTest
@testable import DevDeckCore

/// 임시 저장소에서 실제 git으로 확인한다. 사용자 저장소는 건드리지 않는다.
final class GitTests: XCTestCase {
    private var root = "", repo = GitRepo(path: "")

    override func setUp() async throws {
        root = NSTemporaryDirectory() + "devdeck-test-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root + "/작업", withIntermediateDirectories: true)
        repo = GitRepo(path: root + "/작업")
        _ = await Proc.run(Tools.git, ["init", "-q", "--bare", root + "/remote.git"])
        for a in [["init", "-q", "-b", "main"], ["config", "user.name", "t"], ["config", "user.email", "t@example.com"],
                  ["config", "commit.gpgsign", "false"], ["remote", "add", "origin", root + "/remote.git"]] { try await repo.check(a) }
        try await commit("a.txt", "1\n", "첫 커밋")
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private func write(_ f: String, _ s: String) throws { try s.write(toFile: repo.path + "/" + f, atomically: true, encoding: .utf8) }
    private func read(_ f: String) -> String? { try? String(contentsOfFile: repo.path + "/" + f, encoding: .utf8) }
    private func commit(_ f: String, _ s: String, _ m: String) async throws {
        try write(f, s)
        try await repo.stage(try await repo.status().files)
        try await repo.commit(m, amend: false)
    }
    private func branch(_ n: String) async -> Branch { await repo.branches().first { $0.name == n }! }

    func testStageCommitAmendAndPush() async throws {
        try write("한글 이름.txt", "x\n")
        try write("a.txt", "2\n")
        var s = try await repo.status()
        XCTAssertEqual(Set(s.files.map(\.label)), ["새 파일", "수정"])
        let korean = s.files.first { $0.untracked }!
        let d = await repo.diff(korean)
        XCTAssertTrue(d.contains("+x"))
        try await repo.stage([korean])
        s = try await repo.status()
        XCTAssertEqual(s.files.first { $0.path == "한글 이름.txt" }?.stage, .full)
        try await repo.unstage(s.files)
        try await repo.stage([korean])
        try await repo.commit("둘째\n\n# 본문", amend: false)
        s = try await repo.status()
        XCTAssertEqual(s.files.map(\.path), ["a.txt"], "고르지 않은 파일은 커밋되지 않아야 한다")
        try await repo.commit("둘째 수정", amend: true)
        let log = await repo.log()
        XCTAssertEqual(log.map(\.subject), ["둘째 수정", "첫 커밋"])
        _ = try await repo.push(s)
        s = try await repo.status()
        XCTAssertEqual(s.upstream, "origin/main")
        XCTAssertEqual(s.ahead, 0)
        _ = try await repo.fetch()
        _ = try await repo.pull(.fastForward)
    }

    func testRenameAndDiscard() async throws {
        try await repo.check(["mv", "a.txt", "b.txt"])
        var s = try await repo.status()
        XCTAssertEqual(s.files.first?.original, "a.txt")
        try await repo.discard(s.files[0])
        s = try await repo.status()
        XCTAssertTrue(s.files.isEmpty)
        XCTAssertEqual(read("a.txt"), "1\n")
        try write("a.txt", "bad\n")
        try await repo.discard(try await repo.status().files[0])
        XCTAssertEqual(read("a.txt"), "1\n")
    }

    func testMergeConflictResolveAndAbort() async throws {
        _ = try await repo.createBranch("feature", from: nil)
        try await commit("a.txt", "feature\n", "f")
        _ = try await repo.checkout(await branch("main"))
        try await commit("a.txt", "main\n", "m")
        let feature = await branch("feature")
        do { _ = try await repo.merge(feature); XCTFail("충돌이 나야 한다") } catch {}
        var s = try await repo.status()
        XCTAssertEqual(s.operation, "merge")
        XCTAssertEqual(s.conflicts.count, 1)
        try await repo.abort("merge")
        XCTAssertEqual(read("a.txt"), "main\n")
        _ = try? await repo.merge(feature)
        s = try await repo.status()
        do { try await repo.markResolved(s.conflicts[0]); XCTFail("충돌 표시가 남으면 막아야 한다") } catch {}
        try await repo.resolve(s.conflicts[0], ours: false)
        XCTAssertEqual(read("a.txt"), "feature\n")
        try await repo.continueOperation("merge")
        s = try await repo.status()
        XCTAssertNil(s.operation)
        let log = await repo.log()
        XCTAssertEqual(log.first?.parents, 2)
        let shown = await repo.show(log[0])
        XCTAssertTrue(shown.contains("+feature"))
        _ = try await repo.deleteBranch(feature)
    }

    func testRemoteCheckoutStashAndUnmergedDelete() async throws {
        _ = try await repo.createBranch("x/y", from: nil)
        try await commit("c.txt", "c\n", "c")
        _ = try await repo.push(try await repo.status())
        _ = try await repo.checkout(await branch("main"))
        try await repo.check(["branch", "-D", "x/y"])
        _ = try await repo.checkout(await branch("origin/x/y"))
        var s = try await repo.status()
        XCTAssertEqual(s.branch, "x/y")
        XCTAssertEqual(s.upstream, "origin/x/y")
        try write("new.txt", "n")
        try await repo.stashPush("메모")
        let st = await repo.stashes()
        XCTAssertEqual(st.count, 1)
        _ = try await repo.stashPop(st[0])
        s = try await repo.status()
        XCTAssertEqual(s.files.map(\.path), ["new.txt"])
        _ = try await repo.createBranch("lonely", from: nil)
        try await commit("z.txt", "z", "z")
        _ = try await repo.checkout(await branch("main"))
        let lonely = await branch("lonely")
        do { _ = try await repo.deleteBranch(lonely); XCTFail("머지 안 된 브랜치는 지우면 안 된다") } catch {}
    }
}
