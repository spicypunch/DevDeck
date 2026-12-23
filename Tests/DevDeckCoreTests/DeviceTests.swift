import AVFoundation
import XCTest
@testable import DevDeckCore

/// 연결된 기기가 필요해 DEVDECK_DEVICES=1일 때만 돈다.
final class DeviceTests: XCTestCase {
    private func device(_ p: Platform) async throws -> Device {
        guard ProcessInfo.processInfo.environment["DEVDECK_DEVICES"] == "1" else { throw XCTSkip("기기 테스트 꺼짐") }
        guard let d = await DeviceLister().list().first(where: { $0.platform == p && $0.ready }) else { throw XCTSkip("\(p) 없음") }
        return d
    }
    private func record(_ r: Recorder, seconds: Double) async throws -> Double {
        try await r.start()
        try await Task.sleep(for: .seconds(seconds))
        let f = try await r.stop()
        defer { try? FileManager.default.removeItem(at: f) }
        let a = AVURLAsset(url: f)
        let v = try await a.loadTracks(withMediaType: .video)
        XCTAssertEqual(v.count, 1)
        let t = try await a.load(.duration).seconds
        // 끝부분 화면이 실제로 나오는지 본다.
        _ = try await AVAssetImageGenerator(asset: a).image(at: CMTime(seconds: t * 0.9, preferredTimescale: 600)).image
        return t
    }
    func testAndroidJoinsSegments() async throws {
        let d = try await device(.android)
        let t = try await record(AndroidRecorder(d, segmentLimit: 4), seconds: 10)
        // 화면이 멈춰 있어도 영상 길이가 실제 시간과 같아야 한다.
        XCTAssertEqual(t, 10.4, accuracy: 1)
        let left = await Proc.run(Tools.adb!, ["-s", d.id, "shell", "ls /sdcard | grep -c devdeck_"]).text
        XCTAssertEqual(left.trimmingCharacters(in: .whitespacesAndNewlines), "0")
    }
    func testSimulator() async throws {
        let d = try await device(.simulator)
        let png = try await Capture.screenshot(d)
        XCTAssertTrue(png.starts(with: Capture.pngMagic))
        let t = try await record(SimulatorRecorder(d), seconds: 4)
        print("SIM seconds", t)
        XCTAssertGreaterThan(t, 0)
    }
    func testAssembleKeepsRealTime() async throws {
        let d = try await device(.simulator)
        var parts: [Capture.Part] = []
        for start in [0.0, 5.0] {
            let r = SimulatorRecorder(d)
            try await r.start()
            try await Task.sleep(for: .seconds(2))
            parts.append(.init(file: try await r.stop(), start: start))
        }
        let out = try await Capture.assemble(parts, total: 9)
        defer { (parts.map(\.file) + [out]).forEach { try? FileManager.default.removeItem(at: $0) } }
        let a = AVURLAsset(url: out)
        let t = try await a.load(.duration).seconds
        XCTAssertEqual(t, 9, accuracy: 0.1)
        // 실제로 재생되는 파일인지 끝부분 화면을 꺼내 본다.
        let g = AVAssetImageGenerator(asset: a)
        _ = try await g.image(at: CMTime(seconds: 8, preferredTimescale: 600)).image
    }
}
