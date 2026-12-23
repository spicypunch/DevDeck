import XCTest
@testable import DevDeckCore

final class LogTests: XCTestCase {
    func testLogcatRestoresKermitTagAndMultilineBody() {
        let p = LogParser(.logcat)
        let a = p.parse("2026-12-23 18:39:38.583  8864 21096 E System.out: Error: (AppHttp) ")!
        XCTAssertEqual([a.time, a.pid, a.tag, a.level.letter, a.message], ["12-23 18:39:38.583", "8864", "AppHttp", "E", ""])
        XCTAssertEqual(p.parse("2026-12-23 18:39:38.584  8864 21096 I System.out:   GET https://x")!.tag, "AppHttp")
        XCTAssertEqual(p.parse("2026-12-23 18:39:39.900  8864 21096 I System.out: plain")!.tag, "System.out")
        XCTAssertEqual(p.parse("2026-12-23 18:38:49.117  3765  3765 W adbd    : a: b")!.message, "a: b")
        XCTAssertNil(p.parse("--------- beginning of main"))
    }

    func testSyslog() {
        let p = LogParser(.syslog)
        let e = p.parse("Dec  3 18:43:17.889504 MyApp(CFNetwork)[1581] <Error>: <private> Sent ping 1")!
        XCTAssertEqual([e.time, e.pid, e.tag, e.level.letter, e.message],
                       ["12-03 18:43:17.889", "1581", "MyApp(CFNetwork)", "E", "<private> Sent ping 1"])
        XCTAssertTrue(e.isSystem)
        XCTAssertEqual(p.parse("  continued")!.message, "  continued")
        let ns = "Dec 23 18:43:17.889504 MyApp(Foundation)[1581] <Notice>: hello"
        XCTAssertFalse(p.parse(ns)!.isSystem)
        XCTAssertNil(LogParser(.syslog, dropNSLog: true).parse(ns))
    }

    func testConsole() {
        let p = LogParser(.console)
        let n = p.parse("2026-12-23 18:39:53.124 MyApp[15193:1921924] [Firebase] Version")!
        XCTAssertEqual([n.time, n.pid, n.tag, n.message], ["12-23 18:39:53.124", "15193", "NSLog", "[Firebase] Version"])
        XCTAssertEqual(p.parse("Debug: (AppHttp) x")!.tag, "AppHttp")
        XCTAssertEqual(p.parse("╔═════")!.tag, "AppHttp")
    }

    func testSimulator() {
        let line = #"{"messageType":"Fault","subsystem":"s","category":"net","processImagePath":"\/a\/MyApp","senderImagePath":"\/System\/CFNetwork","timestamp":"2026-12-23 18:39:53.124567+0900","processID":7,"eventMessage":"m"}"#
        let e = LogParser(.simulator).parse(line)!
        XCTAssertEqual([e.time, e.pid, e.tag, e.level.letter, e.message], ["12-23 18:39:53.124", "7", "net", "F", "m"])
        XCTAssertTrue(e.isSystem)
    }

    func testFilter() {
        let e = LogEntry(time: "", pid: "", tag: "AppHttp", level: .debug, message: "GET /users 한글")
        XCTAssertTrue(LogFilter(query: "get 한글 tag:http").matches(e))
        XCTAssertFalse(LogFilter(query: "-users").matches(e))
        XCTAssertFalse(LogFilter(query: "-tag:apphttp").matches(e))
        XCTAssertFalse(LogFilter(minLevel: .info).matches(e))
    }

    func testSplitterKeepsKoreanAcrossChunks() {
        var s = LineSplitter()
        let bytes = Data("가나\r\n다".utf8)
        XCTAssertEqual(s.feed(bytes.prefix(2)), [])
        XCTAssertEqual(s.feed(bytes.dropFirst(2)), ["가나"])
        XCTAssertEqual(s.flush(), ["다"])
    }

    func testDeviceParsers() {
        let d = DeviceLister.parseADB("List of devices attached\nA1 device usb:0 model:Pixel_9\nX unauthorized usb:1\n")
        XCTAssertEqual(d.map(\.name), ["Pixel-9", "X"])
        XCTAssertEqual(d.map(\.ready), [true, false])
        XCTAssertEqual(DeviceLister.parsePackages("package:a.b uid:10815,1010815\r\n").first?.uid, "10815")
    }

    func testOrphansOnlyMatchOwnDetachedProcesses() {
        let ps = """
          10     1 /x/adb -s A logcat -v threadtime -v year --uid=1
          11   500 /x/adb -s A logcat -v threadtime -v year
          12     1 /x/adb -L tcp:5037 fork-server server
          13     1 /opt/homebrew/bin/idevicesyslog -u U --no-colors -x -p MyApp
          14     1 /opt/homebrew/bin/idevicesyslog -u U
        """
        XCTAssertEqual(Orphans.pids(in: ps), [10, 13])
    }
}
