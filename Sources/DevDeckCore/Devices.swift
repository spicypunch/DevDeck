import Foundation

public enum Platform: String, Sendable { case android, iphone, simulator }

public struct Device: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let platform: Platform
    public let ready: Bool
    public init(id: String, name: String, platform: Platform, ready: Bool = true) {
        self.id = id; self.name = name; self.platform = platform; self.ready = ready
    }
}

public struct InstalledApp: Identifiable, Hashable, Sendable {
    public let id: String        // 패키지명 / 번들 ID
    public let name: String
    public let uid: String?      // Android
    public let executable: String? // iOS 프로세스 이름
    public init(id: String, name: String, uid: String? = nil, executable: String? = nil) {
        self.id = id; self.name = name; self.uid = uid; self.executable = executable
    }
}

public actor DeviceLister {
    private var names: [String: String] = [:]
    public init() {}

    public func list() async -> [Device] {
        async let a = android()
        async let i = iphones()
        async let s = simulators()
        return await a + i + s
    }

    public static func parseADB(_ text: String) -> [Device] {
        text.split(separator: "\n").compactMap { line in
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard p.count >= 2, !line.hasPrefix("List of"), !line.hasPrefix("*") else { return nil }
            let model = p.first { $0.hasPrefix("model:") }?.dropFirst(6).replacingOccurrences(of: "_", with: "-")
            let state = p[1]
            guard ["device", "unauthorized", "offline"].contains(state) else { return nil }
            return Device(id: String(p[0]), name: model ?? String(p[0]), platform: .android, ready: state == "device")
        }
    }

    private func android() async -> [Device] {
        guard let adb = Tools.adb else { return [] }
        return Self.parseADB(await Proc.run(adb, ["devices", "-l"], timeout: 10).text)
    }

    private func iphones() async -> [Device] {
        guard let tool = Tools.ideviceID else { return [] }
        let ids = await Proc.run(tool, ["-l"], timeout: 10).text.split(separator: "\n").map(String.init)
        var out: [Device] = []
        for id in ids where !id.isEmpty {
            if names[id] == nil, let n = Tools.idevicename {
                let r = await Proc.run(n, ["-u", id], timeout: 5)
                if r.ok { names[id] = r.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            out.append(Device(id: id, name: names[id] ?? "iPhone", platform: .iphone))
        }
        return out
    }

    private func simulators() async -> [Device] {
        let r = await Proc.run(Tools.xcrun, ["simctl", "list", "devices", "booted", "-j"], timeout: 15)
        guard let j = try? JSONSerialization.jsonObject(with: r.data) as? [String: Any],
              let runtimes = j["devices"] as? [String: [[String: Any]]] else { return [] }
        return runtimes.sorted { $0.key < $1.key }.flatMap { runtime, list in
            list.compactMap { d in
                guard d["state"] as? String == "Booted", let id = d["udid"] as? String, let name = d["name"] as? String,
                      runtime.contains("iOS") else { return nil }
                return Device(id: id, name: name, platform: .simulator)
            }
        }
    }

    public static func parsePackages(_ text: String) -> [InstalledApp] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard line.hasPrefix("package:"), let r = line.range(of: " uid:") else { return nil }
            let id = String(line[line.index(line.startIndex, offsetBy: 8)..<r.lowerBound])
            return InstalledApp(id: id, name: id, uid: String(line[r.upperBound...].prefix { $0.isNumber }))
        }.sorted { $0.id < $1.id }
    }

    public static func apps(on d: Device) async -> [InstalledApp] {
        switch d.platform {
        case .android:
            guard let adb = Tools.adb else { return [] }
            return parsePackages(await Proc.run(adb, ["-s", d.id, "shell", "pm", "list", "packages", "-3", "-U"]).text)
        case .iphone:
            let file = NSTemporaryDirectory() + "devdeck-apps-\(UUID().uuidString).json"
            defer { try? FileManager.default.removeItem(atPath: file) }
            _ = await Proc.run(Tools.xcrun, ["devicectl", "device", "info", "apps", "--device", d.id, "--json-output", file])
            guard let data = FileManager.default.contents(atPath: file),
                  let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = (j["result"] as? [String: Any])?["apps"] as? [[String: Any]] else { return [] }
            return list.compactMap { a in
                guard let id = a["bundleIdentifier"] as? String, let url = (a["url"] as? String).flatMap(URL.init) else { return nil }
                return InstalledApp(id: id, name: a["name"] as? String ?? id,
                                    executable: url.deletingPathExtension().lastPathComponent)
            }.sorted { $0.name < $1.name }
        case .simulator:
            let r = await Proc.run(Tools.xcrun, ["simctl", "listapps", d.id])
            guard let p = try? PropertyListSerialization.propertyList(from: r.data, format: nil) as? [String: [String: Any]]
            else { return [] }
            return p.compactMap { id, a in
                guard a["ApplicationType"] as? String == "User" else { return nil }
                return InstalledApp(id: id, name: a["CFBundleDisplayName"] as? String ?? id,
                                    executable: a["CFBundleExecutable"] as? String)
            }.sorted { $0.name < $1.name }
        }
    }
}
