import Foundation

/// 외부 명령 도구의 위치와 실행 환경.
public enum Tools {
    public static let adb = find("adb", [
        (ProcessInfo.processInfo.environment["ANDROID_HOME"] ?? "") + "/platform-tools/adb",
        NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb",
        "/opt/homebrew/bin/adb", "/usr/local/bin/adb",
    ])
    public static let xcrun = "/usr/bin/xcrun"
    public static let git = "/usr/bin/git"
    public static let idevicesyslog = brew("idevicesyslog")
    public static let ideviceID = brew("idevice_id")
    public static let idevicename = brew("idevicename")

    private static func brew(_ name: String) -> String? {
        find(name, ["/opt/homebrew/bin/" + name, "/usr/local/bin/" + name])
    }

    private static func find(_ name: String, _ candidates: [String]) -> String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Finder로 켠 앱은 PATH가 짧아 깃 훅·git-lfs·gh 인증이 실패한다. 로그인 셸의 PATH를 한 번 읽어 쓴다.
    public static let environment: [String: String] = {
        var env = ProcessInfo.processInfo.environment
        var path = env["PATH"] ?? "/usr/bin:/bin"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "printf '\\n__PATH__%s' \"$PATH\""]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        if (try? p.run()) != nil {
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if p.isRunning { p.terminate() } }
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if let r = out.range(of: "__PATH__", options: .backwards), r.upperBound < out.endIndex {
                path = String(out[r.upperBound...])
            }
        }
        for extra in ["/opt/homebrew/bin", "/usr/local/bin"] where !path.contains(extra) { path += ":" + extra }
        env["PATH"] = path
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        return env
    }()

    /// Gradle은 JDK가 필요하다. JAVA_HOME이 없으면 프로젝트의 Gradle 버전이 지원하는 것을 골라 준다.
    /// 안드로이드 스튜디오에 든 JDK는 스튜디오를 올릴 때마다 새로워져, 예전 Gradle에서는 켜지지도 않는다.
    public static func buildEnvironment(for dir: String) -> [String: String] {
        var env: [String: String] = [:]
        if environment["JAVA_HOME"] == nil, let home = pickJDK(jdks, max: maxJava(gradle: gradleVersion(near: dir))) {
            env["JAVA_HOME"] = home
        }
        let sdk = NSHomeDirectory() + "/Library/Android/sdk"
        if environment["ANDROID_HOME"] == nil, FileManager.default.fileExists(atPath: sdk) { env["ANDROID_HOME"] = sdk }
        return env
    }

    /// 앞에 있을수록 먼저 쓴다. 스튜디오에 든 것이 첫 번째.
    static let jdks: [(home: String, major: Int)] = {
        let fm = FileManager.default
        var homes = ["/Applications/Android Studio.app/Contents/jbr/Contents/Home"]
        for base in ["/Library/Java/JavaVirtualMachines", NSHomeDirectory() + "/Library/Java/JavaVirtualMachines", NSHomeDirectory() + "/.gradle/jdks"] {
            for name in ((try? fm.contentsOfDirectory(atPath: base)) ?? []).sorted() {
                homes.append("\(base)/\(name)/Contents/Home")
                for sub in (try? fm.contentsOfDirectory(atPath: "\(base)/\(name)")) ?? [] { homes.append("\(base)/\(name)/\(sub)/Contents/Home") }
            }
        }
        return homes.compactMap { home in
            guard fm.isExecutableFile(atPath: home + "/bin/java"),
                  let release = try? String(contentsOfFile: home + "/release", encoding: .utf8),
                  let line = release.split(separator: "\n").first(where: { $0.hasPrefix("JAVA_VERSION=") }),
                  let major = Int(line.dropFirst(13).drop { $0 == "\"" }.prefix { $0.isNumber }) else { return nil }
            return (home, major)
        }
    }()

    static func pickJDK(_ all: [(home: String, major: Int)], max: Int) -> String? {
        if let first = all.first, first.major <= max { return first.home }
        return (all.filter { $0.major <= max }.max { $0.major < $1.major } ?? all.first)?.home
    }

    /// Gradle 문서의 호환 표에서, 그 버전이 돌아가는 가장 높은 자바.
    static func maxJava(gradle: String?) -> Int {
        guard let v = gradle?.split(separator: ".").map({ Int($0.prefix { $0.isNumber }) ?? 0 }), let major = v.first else { return .max }
        let minor = v.count > 1 ? v[1] : 0
        let table = [(9, 1, Int.max), (8, 14, 24), (8, 10, 23), (8, 8, 22), (8, 5, 21), (8, 3, 20), (7, 6, 19), (7, 5, 18), (7, 3, 17), (7, 0, 16)]
        return table.first { (major, minor) >= ($0.0, $0.1) }?.2 ?? 11
    }

    static func gradleVersion(near dir: String) -> String? {
        var url = URL(fileURLWithPath: dir)
        for _ in 0..<4 {
            for sub in ["", "android/"] {
                if let t = try? String(contentsOf: url.appendingPathComponent(sub + "gradle/wrapper/gradle-wrapper.properties"), encoding: .utf8),
                   let r = t.range(of: #"gradle-[0-9.]+"#, options: .regularExpression) { return String(t[r].dropFirst(7)) }
            }
            url.deleteLastPathComponent()
        }
        return nil
    }
}

public struct ProcResult: Sendable {
    public let status: Int32
    public let data: Data
    public let stderr: String
    public var ok: Bool { status == 0 }
    public var text: String { String(decoding: data, as: UTF8.self) }
    /// 사용자에게 보여 줄 메시지. 깃은 실패 이유를 stdout에 쓰는 경우도 있어 둘을 합친다.
    public var message: String {
        [stderr, text].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

public struct AppError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum Proc {
    /// 끝날 때까지 기다리는 한 번짜리 명령.
    public static func run(_ exe: String, _ args: [String], cwd: String? = nil, input: String? = nil,
                           env: [String: String] = [:], timeout: TimeInterval = 60) async -> ProcResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                p.environment = Tools.environment.merging(env) { $1 }
                if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                let inPipe = input == nil ? nil : Pipe()
                p.standardInput = inPipe ?? FileHandle.nullDevice
                do { try p.run() } catch {
                    cont.resume(returning: ProcResult(status: -1, data: Data(), stderr: error.localizedDescription))
                    return
                }
                if let inPipe, let input {
                    try? inPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                    try? inPipe.fileHandleForWriting.close()
                }
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                var errData = Data()
                let group = DispatchGroup()
                DispatchQueue.global().async(group: group) {
                    errData = err.fileHandleForReading.readDataToEndOfFile()
                }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()
                killer.cancel()
                cont.resume(returning: ProcResult(status: p.terminationStatus, data: data,
                                                  stderr: String(decoding: errData, as: UTF8.self)))
            }
        }
    }
}

/// 바이트 조각을 줄 단위로 자른다. 한글이 조각 경계에서 깨지지 않도록 바이트로 모은다.
public struct LineSplitter {
    private var rest = Data()
    public init() {}

    public mutating func feed(_ chunk: Data) -> [String] {
        rest.append(chunk)
        var lines: [String] = []
        var start = rest.startIndex
        while let nl = rest[start...].firstIndex(of: 10) {
            var end = nl
            if end > start, rest[end - 1] == 13 { end -= 1 }
            lines.append(String(decoding: rest[start..<end], as: UTF8.self))
            start = nl + 1
        }
        rest = Data(rest[start...])
        return lines
    }

    public mutating func flush() -> [String] {
        defer { rest = Data() }
        return rest.isEmpty ? [] : [String(decoding: rest, as: UTF8.self)]
    }
}

/// 계속 흐르는 명령(로그, 녹화). 콜백은 전용 큐에서 순서대로 불린다.
public final class StreamProcess: @unchecked Sendable {
    private let process = Process()
    private let queue = DispatchQueue(label: "devdeck.stream")
    private var splitter = LineSplitter()
    private let input: Pipe?

    public init(_ exe: String, _ args: [String], cwd: String? = nil, env: [String: String] = [:], interactive: Bool = false,
                onLines: @escaping ([String]) -> Void,
                onExit: @escaping (Int32) -> Void) throws {
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = args
        process.environment = Tools.environment.merging(env) { $1 }
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        input = interactive ? Pipe() : nil
        process.standardInput = input ?? FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let ended = DispatchGroup()
        ended.enter()
        ended.enter()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard let self else { h.readabilityHandler = nil; return }
            if data.isEmpty {
                h.readabilityHandler = nil
                self.queue.async {
                    let tail = self.splitter.flush()
                    if !tail.isEmpty { onLines(tail) }
                    ended.leave()
                }
                return
            }
            self.queue.async {
                let lines = self.splitter.feed(data)
                if !lines.isEmpty { onLines(lines) }
            }
        }
        process.terminationHandler = { _ in ended.leave() }
        ended.notify(queue: queue) { [self] in onExit(process.terminationStatus) }
        do { try process.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            ended.leave(); ended.leave()
            throw error
        }
    }

    public var isRunning: Bool { process.isRunning }
    public func send(_ s: String) { if process.isRunning { try? input?.fileHandleForWriting.write(contentsOf: Data(s.utf8)) } }
    public func interrupt() { if process.isRunning { process.interrupt() } }
    public func stop() { if process.isRunning { process.terminate() } }
    /// devicectl은 받은 종료 신호를 앱에도 넘긴다. 앱은 살려 두고 로그 연결만 끊을 때 쓴다.
    public func kill() { if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) } }
}

/// 앱이 비정상 종료되면 adb·idevicesyslog가 부모 없이 계속 돈다. 이 앱이 띄운 것만 다음 실행 때 정리한다.
public enum Orphans {
    public static func pids(in ps: String) -> [Int32] {
        ps.split(separator: "\n").compactMap { line in
            let p = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard p.count == 3, p[1] == "1" else { return nil }
            let mine = p[2].contains("logcat -v threadtime -v year") || (p[2].contains("idevicesyslog -u") && p[2].contains("--no-colors -x"))
            return mine ? Int32(p[0]) : nil
        }
    }
    public static func cleanUp() async {
        for pid in pids(in: await Proc.run("/bin/ps", ["axo", "pid=,ppid=,command="]).text) { kill(pid, SIGTERM) }
    }
}
