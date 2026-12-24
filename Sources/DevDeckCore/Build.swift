import Foundation

/// 실행 버튼 하나에 해당하는 빌드 구성. IDE가 쓰는 설정 파일에서 읽어, 이름도 IDE에서 보던 그대로다.
public struct BuildConfig: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case gradle(tasks: [String], args: [String])
        case xcode(container: String, scheme: String, configuration: String)
        case flutter(target: String?, args: [String])
    }
    public let name: String
    public let root: String
    public let kind: Kind

    public init(name: String, root: String, kind: Kind) { self.name = name; self.root = root; self.kind = kind }

    public var id: String {
        switch kind {
        case .gradle(let tasks, _): return "gradle|\(root)|\(name)|\(tasks.joined(separator: " "))"
        case .xcode(let c, let s, _): return "xcode|\(c)|\(s)"
        case .flutter: return "flutter|\(root)|\(name)"
        }
    }
    public var isFlutter: Bool { if case .flutter = kind { return true }; return false }

    public func supports(_ p: Platform) -> Bool {
        switch kind {
        case .gradle: return p == .android
        case .xcode: return p != .android
        case .flutter: return true
        }
    }
}

public enum Projects {
    private static let skipped: Set<String> = ["build", "Pods", "node_modules", "DerivedData", "Carthage", "fastlane"]

    /// 폴더에서 실행할 수 있는 구성을 모두 찾는다.
    public static func configs(in repo: String) -> [BuildConfig] {
        if isFlutter(repo) {
            // 플러그인 저장소는 example이 실행할 앱이다.
            let root = exists(repo + "/lib/main.dart") ? repo : exists(repo + "/example/lib/main.dart") ? repo + "/example" : nil
            return root.map(flutter) ?? []
        }
        var out: [BuildConfig] = []
        if exists(repo + "/gradlew") {
            out = ideConfigs(repo).filter { if case .gradle = $0.kind { return true }; return false }
            if out.isEmpty {
                let modules = appModules(repo)
                out = modules.map { BuildConfig(name: "debug" + (modules.count > 1 ? " (\($0))" : ""), root: repo, kind: .gradle(tasks: [$0 + ":installDebug"], args: [])) }
            }
        }
        return out + xcode(repo)
    }

    private static func exists(_ p: String) -> Bool { FileManager.default.fileExists(atPath: p) }
    private static func read(_ p: String) -> String? { try? String(contentsOfFile: p, encoding: .utf8) }
    private static func names(_ dir: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
    }

    static func isFlutter(_ dir: String) -> Bool {
        read(dir + "/pubspec.yaml")?.range(of: #"sdk:\s*flutter"#, options: .regularExpression) != nil
    }

    private static func flutter(_ root: String) -> [BuildConfig] {
        let saved = ideConfigs(root).filter(\.isFlutter)
        return saved.isEmpty ? [BuildConfig(name: "main.dart", root: root, kind: .flutter(target: nil, args: []))] : saved
    }

    // MARK: 안드로이드 스튜디오

    private static func ideConfigs(_ root: String) -> [BuildConfig] {
        var files: [String] = []
        for dir in [root + "/.run", root + "/.idea/runConfigurations"] {
            for f in names(dir) where f.hasSuffix(".xml") { files.append(dir + "/" + f) }
        }
        files.append(root + "/.idea/workspace.xml")
        var out: [BuildConfig] = [], seen = Set<String>()
        for f in files {
            guard let data = FileManager.default.contents(atPath: f) else { continue }
            for c in parseIDE(data, root: root) where seen.insert(c.id).inserted { out.append(c) }
        }
        return out
    }

    public static func parseIDE(_ data: Data, root: String) -> [BuildConfig] {
        guard let doc = try? XMLDocument(data: data), let nodes = try? doc.nodes(forXPath: "//configuration[@type]") else { return [] }
        return nodes.compactMap { node in
            guard let e = node as? XMLElement, let name = e.attribute(forName: "name")?.stringValue,
                  e.attribute(forName: "default")?.stringValue != "true", e.attribute(forName: "temporary")?.stringValue != "true"
            else { return nil }
            func option(_ key: String) -> String? {
                let v = (try? e.nodes(forXPath: ".//option[@name='\(key)']/@value"))?.first?.stringValue
                return v?.isEmpty == false ? v?.replacingOccurrences(of: "$PROJECT_DIR$", with: root) : nil
            }
            switch e.attribute(forName: "type")?.stringValue {
            case "GradleRunConfiguration":
                let tasks = ((try? e.nodes(forXPath: ".//option[@name='taskNames']/list/option/@value")) ?? []).compactMap(\.stringValue)
                // 설정 파일에는 검사·배포용 작업도 섞여 있다. 앱을 실행하는 것만 고른다.
                guard tasks.contains(where: { ["run", "install"].contains(verb($0)) }) else { return nil }
                return BuildConfig(name: name, root: root, kind: .gradle(tasks: tasks, args: words(option("scriptParameters") ?? "")))
            case "FlutterRunConfigurationType":
                var args = words(option("additionalArgs") ?? "")
                if let flavor = option("buildFlavor") { args += ["--flavor", flavor] }
                return BuildConfig(name: name, root: root, kind: .flutter(target: option("filePath"), args: args))
            default: return nil
            }
        }
    }

    /// 셸처럼 띄어쓰기로 나누되 따옴표 안은 묶는다.
    public static func words(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quote: Character?, open = false
        for c in s {
            if let q = quote { if c == q { quote = nil } else { cur.append(c) } }
            else if c == "\"" || c == "'" { quote = c; open = true }
            else if c.isWhitespace { if open || !cur.isEmpty { out.append(cur) }; cur = ""; open = false }
            else { cur.append(c) }
        }
        if open || !cur.isEmpty { out.append(cur) }
        return out
    }

    // MARK: Gradle

    /// "installDevDebug"의 앞 동사. 뒤가 대문자로 이어질 때만 인정한다.
    static func verb(_ task: String) -> String {
        let leaf = task.split(separator: ":").last.map(String.init) ?? task
        for v in ["install", "run", "assemble"] where leaf.hasPrefix(v) && leaf.dropFirst(v.count).first?.isUppercase == true { return v }
        return ""
    }

    static func appModules(_ root: String) -> [String] {
        folders(root, depth: 3).filter { dir in
            ["build.gradle.kts", "build.gradle"].contains { file in
                guard let t = read(dir + "/" + file) else { return false }
                return t.contains("applicationId") || t.range(of: #"["']com\.android\.application["'](?!.*apply false)"#, options: .regularExpression) != nil
            }
        }
        .map { dir in dir == root ? "" : ":" + dir.dropFirst(root.count + 1).replacingOccurrences(of: "/", with: ":") }
    }

    /// 프로젝트의 모든 설치 작업을 Gradle에 물어본다. Gradle이 켜져야 해서 몇십 초 걸릴 수 있다.
    public static func allVariants(_ root: String) async throws -> [BuildConfig] {
        let modules = appModules(root)
        guard !modules.isEmpty else { throw AppError("안드로이드 앱 모듈을 찾지 못했습니다.") }
        var out: [BuildConfig] = []
        for m in modules {
            let r = await Proc.run("/bin/sh", ["gradlew", "-q", "--console=plain", m + ":tasks", "--group=install"], cwd: root,
                                   env: Tools.buildEnvironment(for: root), timeout: 600)
            guard r.ok else { throw AppError(r.message) }
            for v in installTasks(r.text) {
                let task = m + ":install" + v.prefix(1).uppercased() + v.dropFirst()
                out.append(BuildConfig(name: modules.count > 1 ? "\(v) (\(m))" : v, root: root, kind: .gradle(tasks: [task], args: [])))
            }
        }
        return out
    }

    static func installTasks(_ text: String) -> [String] {
        text.split(separator: "\n").compactMap { line in
            let name = line.split(separator: " ").first.map(String.init) ?? ""
            guard verb(name) == "install", !name.hasSuffix("AndroidTest") else { return nil }
            let v = name.dropFirst(7)
            return v.prefix(1).lowercased() + v.dropFirst()
        }
    }

    /// 방금 만든 APK의 패키지명. AGP가 남기는 기록에서 작업 이름과 같은 변형을 찾는다.
    public static func applicationID(root: String, tasks: [String]) -> String? {
        for task in tasks {
            let parts = task.split(separator: ":").map(String.init)
            guard let leaf = parts.last else { continue }
            let variant = leaf.dropFirst(verb(leaf).count).lowercased()
            let dirs = parts.count > 1 || task.hasPrefix(":") ? [root + "/" + parts.dropLast().joined(separator: "/")]
                : appModules(root).map { root + $0.replacingOccurrences(of: ":", with: "/") }
            for dir in dirs {
                let base = dir + "/build/outputs/apk"
                guard let walk = FileManager.default.enumerator(atPath: base) else { continue }
                for case let f as String in walk where f.hasSuffix("output-metadata.json") {
                    guard let d = FileManager.default.contents(atPath: base + "/" + f),
                          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                          (j["variantName"] as? String)?.lowercased() == variant else { continue }
                    return j["applicationId"] as? String
                }
            }
            // 빌드 폴더를 다른 곳에 두는 프로젝트는 빌드 파일에 적힌 이름을 쓴다.
            for dir in dirs {
                for file in ["build.gradle.kts", "build.gradle"] {
                    guard let t = read(dir + "/" + file),
                          let m = t.range(of: #"applicationId\s*=?\s*["'][^"']+["']"#, options: .regularExpression) else { continue }
                    return t[m].split(whereSeparator: { $0 == "\"" || $0 == "'" }).last.map(String.init)
                }
            }
        }
        return nil
    }

    /// 설치까지만 하는 작업인지. run…은 프로젝트가 직접 앱을 켠다.
    public static func needsLaunch(_ tasks: [String]) -> Bool { !tasks.contains { verb($0) == "run" } }

    // MARK: Xcode

    private static func xcode(_ repo: String) -> [BuildConfig] {
        var out: [BuildConfig] = []
        for dir in folders(repo, depth: 1) {
            let files = names(dir)
            let projects = files.filter { $0.hasSuffix(".xcodeproj") }
            guard !projects.isEmpty else { continue }
            let container = dir + "/" + (files.first { $0.hasSuffix(".xcworkspace") } ?? projects[0])
            for p in projects.map({ dir + "/" + $0 }) {
                let shared = p + "/xcshareddata/xcschemes"
                let personal = names(p + "/xcuserdata").map { p + "/xcuserdata/" + $0 + "/xcschemes" }
                for folder in [shared] + personal {
                    for f in names(folder) where f.hasSuffix(".xcscheme") {
                        guard let d = FileManager.default.contents(atPath: folder + "/" + f), let c = runConfiguration(d) else { continue }
                        let scheme = String(f.dropLast(9))
                        let config = BuildConfig(name: scheme, root: repo, kind: .xcode(container: container, scheme: scheme, configuration: c))
                        if !out.contains(where: { $0.id == config.id }) { out.append(config) }
                    }
                }
            }
        }
        return out
    }

    /// 앱을 실행하는 스킴의 빌드 구성 이름. 라이브러리 스킴이면 nil.
    static func runConfiguration(_ data: Data) -> String? {
        guard let doc = try? XMLDocument(data: data),
              let launch = try? doc.nodes(forXPath: "//LaunchAction").first as? XMLElement,
              let app = try? launch.nodes(forXPath: "BuildableProductRunnable/BuildableReference/@BuildableName").first?.stringValue,
              app.hasSuffix(".app") else { return nil }
        return launch.attribute(forName: "buildConfiguration")?.stringValue ?? "Debug"
    }

    public struct Product: Sendable { public let path: String, bundleID: String }

    public static func product(_ json: Data) -> Product? {
        guard let list = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { return nil }
        return list.lazy.compactMap { $0["buildSettings"] as? [String: String] }
            .first { $0["PRODUCT_TYPE"] == "com.apple.product-type.application" }
            .flatMap { s in
                guard let dir = s["TARGET_BUILD_DIR"], let name = s["WRAPPER_NAME"], let id = s["PRODUCT_BUNDLE_IDENTIFIER"] else { return nil }
                return Product(path: dir + "/" + name, bundleID: id)
            }
    }

    private static func folders(_ root: String, depth: Int) -> [String] {
        guard depth > 0 else { return [root] }
        return [root] + names(root).filter { !$0.hasPrefix(".") && !skipped.contains($0) && !$0.contains(".xc") }.flatMap { n -> [String] in
            var dir: ObjCBool = false
            let p = root + "/" + n
            guard FileManager.default.fileExists(atPath: p, isDirectory: &dir), dir.boolValue else { return [] }
            return folders(p, depth: depth - 1)
        }
    }

    // MARK: 플러터

    /// 프로젝트가 정한 버전을 먼저 쓴다.
    public static func flutterTool(_ root: String) -> String? {
        var found = [root + "/.fvm/flutter_sdk"]
        if let line = read(root + "/android/local.properties")?.split(separator: "\n").first(where: { $0.hasPrefix("flutter.sdk=") }) {
            found.append(String(line.dropFirst(12)))
        }
        let path = (Tools.environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/flutter" }
        return (found.map { $0 + "/bin/flutter" } + path + [NSHomeDirectory() + "/fvm/default/bin/flutter", NSHomeDirectory() + "/flutter/bin/flutter"])
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

public enum BuildLine {
    public enum Severity: Sendable { case normal, warning, error, success }

    public static func severity(_ s: String) -> Severity {
        if s.contains("BUILD SUCCESSFUL") || s.contains("BUILD SUCCEEDED") { return .success }
        if s.hasPrefix("e: ") || s.contains("error: ") || s.hasPrefix("Error: ") || s.hasPrefix("FAILURE:") || s.contains("BUILD FAILED")
            || (s.hasPrefix("> Task") && s.hasSuffix("FAILED")) || s.hasPrefix("* What went wrong") || s.range(of: #"\.dart:\d+:\d+: Error:"#, options: .regularExpression) != nil { return .error }
        if s.hasPrefix("w: ") || s.contains("warning: ") { return .warning }
        return .normal
    }

    /// 오류 줄과 바로 뒤 설명만 모은다. 표시할 오류가 없으면 끝부분을 준다.
    public static func errors(in lines: [String]) -> String {
        var keep = IndexSet()
        for (i, l) in lines.enumerated() where severity(l) == .error { keep.insert(integersIn: i..<min(i + 5, lines.count)) }
        guard !keep.isEmpty else { return lines.suffix(60).joined(separator: "\n") }
        return keep.prefix(300).map { lines[$0] }.joined(separator: "\n")
    }
}

/// xcodebuild는 명령마다 긴 인자를 들여써서 쏟아낸다. 무엇을 하는지와 오류만 남긴다.
public struct XcodeFilter {
    private var afterError = 0
    public init() {}
    public mutating func keep(_ s: String) -> Bool {
        if BuildLine.severity(s) != .normal { afterError = 4; return true }
        if afterError > 0 { afterError -= 1; return true }
        if s.hasPrefix("note: ") { return false }
        return !s.isEmpty && s.first?.isWhitespace == false
    }
}

/// `flutter run --machine`이 주고받는 JSON.
public enum FlutterEvent: Equatable, Sendable {
    case appStart(id: String), started, stopped(error: String?), progress(String), log(String), ignored

    public static func parse(_ line: String) -> FlutterEvent {
        guard line.hasPrefix("[{"), let list = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [[String: Any]],
              let m = list.first else { return .log(line) }
        let p = m["params"] as? [String: Any] ?? [:]
        switch m["event"] as? String {
        case "app.start": return .appStart(id: p["appId"] as? String ?? "")
        case "app.started": return .started
        case "app.stop": return .stopped(error: p["error"] as? String)
        case "app.progress": return (p["message"] as? String).map { .progress($0) } ?? .ignored
        case "app.log": return .log([p["log"], p["stackTrace"]].compactMap { $0 as? String }.joined(separator: "\n"))
        case "daemon.logMessage":
            let text = [p["message"], p["stackTrace"]].compactMap { $0 as? String }.joined(separator: "\n")
            return .log((p["level"] as? String == "error" ? "Error: " : "") + text)
        case nil:
            if let e = m["error"] { return .log("Error: \(e)") }
            if let r = m["result"] as? [String: Any], let text = r["message"] as? String, !text.isEmpty {
                return .log((r["code"] as? Int ?? 0) == 0 ? text : "Error: " + text)
            }
            return .ignored
        default: return .ignored
        }
    }

    /// 안드로이드에서는 시스템 로그까지 쏟아져 print가 묻힌다. 플러터가 남긴 것과 오류만 보인다.
    public static func isNoise(_ line: String) -> Bool {
        line.range(of: #"^[VDIW]/(?!flutter\b)[^(]*\(\s*\d+\): "#, options: .regularExpression) != nil
    }

    public static func request(_ id: Int, _ method: String, _ params: [String: Any]) -> String {
        let d = try? JSONSerialization.data(withJSONObject: [["id": id, "method": method, "params": params]], options: .sortedKeys)
        return String(decoding: d ?? Data(), as: UTF8.self) + "\n"
    }
}
