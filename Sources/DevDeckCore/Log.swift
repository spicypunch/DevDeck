import Foundation

public enum LogLevel: Int, CaseIterable, Comparable, Sendable {
    case verbose, debug, info, warn, error, fatal
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    public var letter: String { ["V", "D", "I", "W", "E", "F"][rawValue] }
    public var title: String { ["Verbose", "Debug", "Info", "Warn", "Error", "Fatal"][rawValue] }

    init(androidLetter c: Character) {
        switch c {
        case "V": self = .verbose
        case "D": self = .debug
        case "W": self = .warn
        case "E": self = .error
        case "F", "A": self = .fatal
        default: self = .info
        }
    }

    init(appleType t: some StringProtocol) {
        switch t {
        case "Debug": self = .debug
        case "Error": self = .error
        case "Fault": self = .fatal
        case "Warning": self = .warn
        default: self = .info
        }
    }
}

public struct LogEntry: Identifiable, Sendable {
    public var id = 0
    public var time: String
    public var pid: String
    public var tag: String
    public var level: LogLevel
    public var message: String
    /// iOS에서 앱 코드가 아니라 애플 프레임워크가 남긴 로그.
    public var isSystem = false

    public init(time: String, pid: String, tag: String, level: LogLevel, message: String, isSystem: Bool = false) {
        self.time = time; self.pid = pid; self.tag = tag
        self.level = level; self.message = message; self.isSystem = isSystem
    }

    public var line: String { "\(time) \(pid) \(level.letter) \(tag): \(message)" }
}

public enum LogSource: Sendable { case logcat, syslog, simulator, console }

/// 줄을 LogEntry로 바꾼다. 이어지는 줄의 태그를 물려받으려고 직전 상태를 기억하므로 스트림마다 하나씩 쓴다.
public final class LogParser {
    private let source: LogSource
    /// 콘솔과 시스템 로그를 함께 볼 때 NSLog가 두 번 나오지 않게 한쪽을 버린다.
    private let dropNSLog: Bool
    private var last: LogEntry?
    private var lastThread = ""
    private let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f
    }()

    public init(_ source: LogSource, dropNSLog: Bool = false) {
        self.source = source
        self.dropNSLog = dropNSLog
    }

    public func parse(_ line: String) -> LogEntry? {
        switch source {
        case .logcat: return logcat(line)
        case .syslog: return syslog(line)
        case .simulator: return simulator(line)
        case .console: return console(line)
        }
    }

    /// Kermit CommonWriter 형식 `Debug: (Tag) message`를 풀어 실제 레벨과 태그를 되찾는다.
    static func kermit(_ s: String) -> (LogLevel, String, String)? {
        guard let colon = s.firstIndex(of: ":"), s.distance(from: s.startIndex, to: colon) <= 7 else { return nil }
        let level: LogLevel
        switch s[..<colon] {
        case "Verbose": level = .verbose
        case "Debug": level = .debug
        case "Info": level = .info
        case "Warn": level = .warn
        case "Error": level = .error
        case "Assert": level = .fatal
        default: return nil
        }
        let body = s[s.index(after: colon)...]
        guard body.hasPrefix(" ("), let close = body.firstIndex(of: ")") else { return nil }
        let tag = body[body.index(body.startIndex, offsetBy: 2)..<close]
        return (level, String(tag), String(body[body.index(after: close)...].drop { $0 == " " }))
    }

    // 2026-12-23 18:38:48.922  1494  2678 I Tag    : message
    private func logcat(_ line: String) -> LogEntry? {
        if line.hasPrefix("---------") || line.isEmpty { return nil }
        let p = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
        guard p.count == 6, p[0].count == 10, p[4].count == 1, Int(p[2]) != nil else {
            return LogEntry(time: clock.string(from: Date()), pid: "", tag: "logcat", level: .warn, message: line)
        }
        var tag = "", message = String(p[5])
        if let r = p[5].range(of: ": ") {
            tag = p[5][..<r.lowerBound].trimmingCharacters(in: .whitespaces)
            message = String(p[5][r.upperBound...])
        } else if p[5].hasSuffix(":") {
            tag = p[5].dropLast().trimmingCharacters(in: .whitespaces)
            message = ""
        }
        var e = LogEntry(time: p[0].dropFirst(5) + " " + p[1], pid: String(p[2]), tag: tag,
                         level: LogLevel(androidLetter: p[4].first!), message: message)
        guard tag == "System.out" else { return e }
        let thread = p[2] + "-" + p[3]
        if let (level, tag, message) = Self.kermit(message) {
            e.level = level; e.tag = tag; e.message = message
            last = e
            lastThread = String(thread)
        } else if let last, lastThread == thread, Self.isClose(last.time, e.time) {
            // 여러 줄 println은 줄마다 따로 찍힌다.
            e.level = last.level; e.tag = last.tag
            self.last = e
        } else {
            last = nil
        }
        return e
    }

    private static func isClose(_ a: String, _ b: String) -> Bool {
        guard a.dropLast(6) == b.dropLast(6), let x = Double(a.suffix(6)), let y = Double(b.suffix(6)) else { return false }
        return abs(y - x) < 0.03
    }

    private static let months = ["Jan": "01", "Feb": "02", "Mar": "03", "Apr": "04", "May": "05", "Jun": "06",
                                 "Jul": "07", "Aug": "08", "Sep": "09", "Oct": "10", "Nov": "11", "Dec": "12"]

    // Dec 23 18:38:43.999606 MyApp(UIKitCore)[73] <Debug>: message
    private func syslog(_ line: String) -> LogEntry? {
        if line.hasPrefix("[connected") || line.hasPrefix("[disconnected") { return nil }
        let p = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard p.count == 4, let month = Self.months[String(p[0])], p[2].count >= 8,
              let mark = p[3].range(of: "] <"), let open = p[3][..<mark.lowerBound].lastIndex(of: "["),
              let close = p[3][mark.upperBound...].range(of: ">: ") ?? p[3][mark.upperBound...].range(of: ">:")
        else {
            // 여러 줄 메시지의 이어지는 줄
            guard var e = last else { return nil }
            e.message = line
            return e
        }
        let process = p[3][..<open]
        var library = ""
        if let paren = process.firstIndex(of: "("), process.hasSuffix(")") {
            library = String(process[process.index(after: paren)...].dropLast())
        }
        let day = p[1].count == 1 ? "0" + p[1] : String(p[1])
        let e = LogEntry(time: "\(month)-\(day) \(p[2].prefix(12))",
                         pid: String(p[3][p[3].index(after: open)..<mark.lowerBound]),
                         tag: String(process), level: LogLevel(appleType: p[3][mark.upperBound..<close.lowerBound]),
                         message: String(p[3][close.upperBound...]), isSystem: Self.isSystemLibrary(library))
        if dropNSLog, library == "Foundation" { last = nil; return nil }
        last = e
        return e
    }

    static func isSystemLibrary(_ library: String) -> Bool {
        !(library.isEmpty || library == "Foundation" || library.hasSuffix(".debug.dylib"))
    }

    private func simulator(_ line: String) -> LogEntry? {
        guard line.hasPrefix("{"),
              let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let message = j["eventMessage"] as? String else { return nil }
        let sender = j["senderImagePath"] as? String ?? ""
        let library = (sender as NSString).lastPathComponent
        if dropNSLog, library == "Foundation" { return nil }
        let category = j["category"] as? String ?? "", subsystem = j["subsystem"] as? String ?? ""
        let process = ((j["processImagePath"] as? String ?? "") as NSString).lastPathComponent
        let time = (j["timestamp"] as? String ?? "").dropFirst(5).prefix(18)
        return LogEntry(time: String(time), pid: (j["processID"] as? Int).map(String.init) ?? "",
                        tag: !category.isEmpty ? category : !subsystem.isEmpty ? subsystem : process,
                        level: LogLevel(appleType: j["messageType"] as? String ?? ""), message: message,
                        isSystem: !(library == "Foundation" || sender.contains("/Containers/Bundle/Application/")))
    }

    private func console(_ line: String) -> LogEntry? {
        if let (level, tag, message) = Self.kermit(line) {
            let e = LogEntry(time: clock.string(from: Date()), pid: "", tag: tag, level: level, message: message)
            last = e
            return e
        }
        // NSLog: 2026-12-23 18:39:53.124 MyApp[15193:1921924] message
        let p = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        if p.count >= 3, p[0].count == 10, p[0].dropFirst(4).first == "-", p[1].count >= 12,
           p[2].hasSuffix("]"), let open = p[2].firstIndex(of: "[") {
            let e = LogEntry(time: p[0].dropFirst(5) + " " + p[1].prefix(12),
                             pid: String(p[2][p[2].index(after: open)...].prefix { $0 != ":" && $0 != "]" }),
                             tag: "NSLog", level: .info, message: p.count == 4 ? String(p[3]) : "")
            last = e
            return e
        }
        return LogEntry(time: clock.string(from: Date()), pid: last?.pid ?? "", tag: last?.tag ?? "stdout",
                        level: last?.level ?? .info, message: line)
    }
}

/// 검색어: 띄어쓰기는 모두 포함, `-단어`는 제외, `tag:이름`은 태그만.
public struct LogFilter: Equatable, Sendable {
    public var minLevel: LogLevel = .verbose
    public var hideSystem = false
    private var include: [String] = [], exclude: [String] = [], tags: [String] = [], excludeTags: [String] = []

    public init(query: String = "", minLevel: LogLevel = .verbose, hideSystem: Bool = false) {
        self.minLevel = minLevel
        self.hideSystem = hideSystem
        for word in query.split(separator: " ").map(String.init) {
            if word.hasPrefix("tag:") { if word.count > 4 { tags.append(String(word.dropFirst(4))) } }
            else if word.hasPrefix("-tag:") { if word.count > 5 { excludeTags.append(String(word.dropFirst(5))) } }
            else if word.hasPrefix("-"), word.count > 1 { exclude.append(String(word.dropFirst())) }
            else { include.append(word) }
        }
    }

    public func matches(_ e: LogEntry) -> Bool {
        if e.level < minLevel || (hideSystem && e.isSystem) { return false }
        func has(_ s: String, _ w: String) -> Bool { s.range(of: w, options: .caseInsensitive) != nil }
        return tags.allSatisfy { has(e.tag, $0) } && !excludeTags.contains { has(e.tag, $0) }
            && include.allSatisfy { has(e.message, $0) || has(e.tag, $0) }
            && !exclude.contains { has(e.message, $0) || has(e.tag, $0) }
    }
}
