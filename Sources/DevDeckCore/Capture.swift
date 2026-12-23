import AVFoundation
import CoreImage
import CoreMediaIO
import Foundation

public enum Capture {
    static let pngMagic = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    public static func screenshot(_ d: Device) async throws -> Data {
        switch d.platform {
        case .android:
            guard let adb = Tools.adb else { throw AppError("adb를 찾지 못했습니다.") }
            let r = await Proc.run(adb, ["-s", d.id, "exec-out", "screencap", "-p"], timeout: 20)
            // 화면이 여러 개인 기기는 PNG 앞에 경고 글이 섞인다.
            guard let start = r.data.range(of: pngMagic)?.lowerBound else {
                throw AppError("캡처하지 못했습니다. " + r.stderr)
            }
            return Data(r.data[start...])
        case .simulator:
            let file = NSTemporaryDirectory() + "devdeck-\(UUID().uuidString).png"
            defer { try? FileManager.default.removeItem(atPath: file) }
            let r = await Proc.run(Tools.xcrun, ["simctl", "io", d.id, "screenshot", "--type=png", file], timeout: 20)
            guard let data = FileManager.default.contents(atPath: file) else { throw AppError("캡처하지 못했습니다. " + r.message) }
            return data
        case .iphone:
            return try await IPhoneScreen.screenshot(d)
        }
    }

    /// iPhone 화면 장치를 미리 깨워 첫 캡처를 빠르게 하고, 로그를 보는 도중 USB가 전환되지 않게 한다.
    public static func prepare(_ d: Device) async {
        guard d.platform == .iphone, AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        IPhoneScreen.allowScreenDevices()
        for _ in 0..<30 where IPhoneScreen.screens().isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
    }

    public static func recorder(for d: Device) -> Recorder {
        switch d.platform {
        case .android: return AndroidRecorder(d)
        case .simulator: return SimulatorRecorder(d)
        case .iphone: return IPhoneRecorder(d)
        }
    }

    static func tempFile(_ ext: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DevDeck", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(UUID().uuidString + "." + ext)
    }

    public struct Part: Sendable {
        let file: URL
        /// 녹화 시작부터 이 파일이 시작된 때까지의 실제 시간(초)
        let start: Double
    }

    /// 녹화 파일들을 다시 압축하지 않고 실제 시간에 맞춰 하나로 만든다.
    /// 안드로이드는 화면이 바뀔 때만 프레임을 남겨, 그대로 두면 멈춰 있던 시간이 영상에서 사라진다.
    static func assemble(_ parts: [Part], total: Double) async throws -> URL {
        let out = tempFile("mp4")
        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        var input: AVAssetWriterInput?
        var last = CMTime(value: -1, timescale: 90_000)
        for part in parts.sorted(by: { $0.start < $1.start }) {
            let asset = AVURLAsset(url: part.file)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { continue }
            if input == nil {
                let i = AVAssetWriterInput(mediaType: .video, outputSettings: nil,
                                           sourceFormatHint: try await track.load(.formatDescriptions).first)
                i.transform = try await track.load(.preferredTransform)
                i.expectsMediaDataInRealTime = false
                writer.add(i)
                guard writer.startWriting() else { throw writer.error ?? AppError("녹화 파일을 만들지 못했습니다.") }
                writer.startSession(atSourceTime: .zero)
                input = i
            }
            let offset = CMTime(seconds: part.start, preferredTimescale: 90_000)
            func append(_ sample: CMSampleBuffer, at pts: CMTime) async throws {
                var time = CMTimeConvertScale(pts, timescale: 90_000, method: .default) + offset
                if time <= last { time = last + CMTime(value: 1, timescale: 90_000) }
                if last.value < 0 { time = .zero }
                var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
                var copy: CMSampleBuffer?
                CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1,
                                                      sampleTimingArray: &timing, sampleBufferOut: &copy)
                while input?.isReadyForMoreMediaData == false, writer.status == .writing { try await Task.sleep(for: .milliseconds(5)) }
                guard let copy, input?.append(copy) == true else { throw writer.error ?? AppError("녹화 파일을 만들지 못했습니다.") }
                last = time
            }
            if try await track.load(.timeRange).duration == .zero {
                // 프레임이 하나뿐인 파일은 길이가 0이라 AVAssetReader가 아무것도 주지 않는다.
                if let sample = try await onlySample(of: track, in: part.file) { try await append(sample, at: .zero) }
                continue
            }
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            guard reader.startReading() else { continue }
            while let sample = output.copyNextSampleBuffer() {
                if sample.numSamples == 1 { try await append(sample, at: sample.presentationTimeStamp) }
            }
        }
        guard let input, last.value >= 0 else { throw AppError("녹화된 내용이 없습니다.") }
        // 마지막 프레임을 녹화를 멈춘 순간까지 늘린다.
        writer.endSession(atSourceTime: max(CMTime(seconds: total, preferredTimescale: 90_000), last + CMTime(value: 3000, timescale: 90_000)))
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? AppError("녹화 파일을 만들지 못했습니다.") }
        return out
    }
}

extension Capture {
    private static func onlySample(of track: AVAssetTrack, in file: URL) async throws -> CMSampleBuffer? {
        guard let range = track.makeSampleCursor(presentationTimeStamp: .zero)?.currentSampleStorageRange, range.length > 0,
              let format = try await track.load(.formatDescriptions).first else { return nil }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(range.offset))
        guard let data = try handle.read(upToCount: Int(range.length)), data.count == Int(range.length) else { return nil }
        let block = try CMBlockBuffer(length: data.count, flags: .assureMemoryNow)
        try data.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
        return try CMSampleBuffer(dataBuffer: block, formatDescription: format, numSamples: 1,
                                  sampleTimings: [CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)],
                                  sampleSizes: [data.count])
    }
}

public protocol Recorder: AnyObject {
    func start() async throws
    func stop() async throws -> URL
}

/// screenrecord는 한 번에 3분이 한계라, 멈출 때까지 이어서 여러 파일로 찍고 합친다.
final class AndroidRecorder: Recorder, @unchecked Sendable {
    private let d: Device
    private let prefix = "/sdcard/devdeck_\(Int(Date().timeIntervalSince1970))"
    private let lock = NSLock()
    private var remotePID: String?
    private var stopping = false
    private var remoteFiles: [(path: String, began: Date)] = []
    private var stoppedAt = Date()
    private var endedAt: Date?
    private var loop: Task<String?, Never>?
    private let segmentLimit: Int

    init(_ d: Device, segmentLimit: Int = 180) { self.d = d; self.segmentLimit = segmentLimit }

    private func sync<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    func start() async throws {
        guard Tools.adb != nil else { throw AppError("adb를 찾지 못했습니다.") }
        loop = Task.detached { [self] in
            var n = 0
            while !sync({ stopping }) {
                let begin = Date()
                let error = await segment(n)
                n += 1
                if sync({ stopping }) { return nil }
                // 제한 시간보다 훨씬 일찍 끝났으면 기기가 거부했거나 연결이 끊긴 것이다.
                if Date().timeIntervalSince(begin) < Double(segmentLimit) * 0.8 {
                    return error.isEmpty ? "녹화가 중간에 끝났습니다." : error
                }
            }
            return nil
        }
        for _ in 0..<50 {
            if sync({ remotePID }) != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(400))
        if sync({ remotePID }) == nil {
            sync { stopping = true }
            throw AppError("녹화를 시작하지 못했습니다.")
        }
    }

    private func segment(_ n: Int) async -> String {
        let file = "\(prefix)_\(n).mp4"
        sync { remoteFiles.append((file, Date())) }
        return await withCheckedContinuation { cont in
            var output: [String] = []
            do {
                _ = try StreamProcess(Tools.adb!, ["-s", d.id, "shell",
                    "echo PID:$$; exec screenrecord --bit-rate 12000000 --time-limit \(segmentLimit) \(file)"],
                    onLines: { [self] lines in
                        for l in lines {
                            if l.hasPrefix("PID:") {
                                let pid = String(l.dropFirst(4))
                                let late = sync {
                                    remotePID = pid
                                    if let i = remoteFiles.lastIndex(where: { $0.path == file }) { remoteFiles[i].began = Date() }
                                    return stopping
                                }
                                if late { Task { await self.interrupt(pid) } }
                            } else { output.append(l) }
                        }
                    },
                    onExit: { [self] _ in
                        sync { remotePID = nil; endedAt = Date() }
                        cont.resume(returning: output.joined(separator: "\n"))
                    })
            } catch { cont.resume(returning: error.localizedDescription) }
        }
    }

    private func interrupt(_ pid: String) async {
        _ = await Proc.run(Tools.adb!, ["-s", d.id, "shell", "kill", "-2", pid], timeout: 10)
    }

    func stop() async throws -> URL {
        let pid = sync { stopping = true; stoppedAt = Date(); return remotePID }
        if let pid { await interrupt(pid) }
        let failure = await loop?.value ?? nil
        var parts: [Capture.Part] = [], pullError = ""
        let remotes = sync { remoteFiles }
        let origin = remotes.first?.began ?? stoppedAt
        for (remote, began) in remotes {
            let local = Capture.tempFile("mp4")
            let r = await Proc.run(Tools.adb!, ["-s", d.id, "pull", remote, local.path], timeout: 300)
            if r.ok {
                _ = await Proc.run(Tools.adb!, ["-s", d.id, "shell", "rm", "-f", remote], timeout: 10)
                if let v = try? await AVURLAsset(url: local).loadTracks(withMediaType: .video), !v.isEmpty {
                    parts.append(.init(file: local, start: began.timeIntervalSince(origin)))
                }
            } else { pullError = r.message }
        }
        if parts.isEmpty { throw AppError(failure ?? "녹화 파일을 가져오지 못했습니다. \(pullError)") }
        // 도중에 케이블이 빠졌다면 그때까지의 길이만 살린다.
        let end = failure == nil ? stoppedAt : min(stoppedAt, sync { endedAt ?? stoppedAt })
        let result = try await Capture.assemble(parts, total: end.timeIntervalSince(origin))
        parts.forEach { try? FileManager.default.removeItem(at: $0.file) }
        return result
    }
}

final class SimulatorRecorder: Recorder, @unchecked Sendable {
    private let d: Device
    private let file = Capture.tempFile("mp4")
    private var proc: StreamProcess?
    private var output = ""
    private var exited: AsyncStream<Void>?
    init(_ d: Device) { self.d = d }

    func start() async throws {
        let (ready, readyC) = AsyncStream<Bool>.makeStream()
        let (done, doneC) = AsyncStream<Void>.makeStream()
        exited = done
        proc = try StreamProcess(Tools.xcrun, ["simctl", "io", d.id, "recordVideo", "--codec=h264", "--force", file.path],
            onLines: { [self] lines in
                output += lines.joined(separator: "\n")
                if lines.contains(where: { $0.contains("Recording started") }) { readyC.yield(true) }
            },
            onExit: { _ in readyC.yield(false); readyC.finish(); doneC.finish() })
        for await ok in ready {
            if ok { return }
            throw AppError("녹화를 시작하지 못했습니다. " + output)
        }
    }

    func stop() async throws -> URL {
        proc?.interrupt()
        if let exited { for await _ in exited {} }
        guard FileManager.default.fileExists(atPath: file.path) else { throw AppError("녹화하지 못했습니다. " + output) }
        return file
    }
}

/// USB로 연결된 iPhone 화면. QuickTime의 '새로운 동영상 녹화'와 같은 경로를 쓴다.
enum IPhoneScreen {
    static func allowScreenDevices() {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, 4, &allow)
    }

    static func screens() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices
    }

    static func input(_ d: Device) async throws -> AVCaptureDeviceInput {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            throw AppError("iPhone 화면을 받으려면 카메라 권한이 필요합니다. 시스템 설정 > 개인정보 보호 및 보안 > 카메라에서 DevDeck을 켜 주세요.")
        }
        allowScreenDevices()
        // 처음 쓸 때 iPhone이 화면 장치로 바뀌는 데 10초 넘게 걸리기도 한다.
        for _ in 0..<120 {
            // 이 장치의 uniqueID는 UDID와 무관한 값이라 이름으로만 찾을 수 있다.
            let found = screens().filter { $0.localizedName == d.name }
            if found.count > 1 { throw AppError("이름이 '\(d.name)'인 iPhone이 여러 대라 구분할 수 없습니다. 하나만 연결해 주세요.") }
            if let match = found.first { return try AVCaptureDeviceInput(device: match) }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw AppError("iPhone 화면을 찾지 못했습니다. USB로 연결하고 잠금을 푼 뒤 다시 시도해 주세요.")
    }

    static func screenshot(_ d: Device) async throws -> Data {
        let session = AVCaptureSession()
        let input = try await input(d)
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        let grabber = FrameGrabber()
        output.setSampleBufferDelegate(grabber, queue: DispatchQueue(label: "devdeck.frame"))
        guard session.canAddInput(input), session.canAddOutput(output) else { throw AppError("iPhone 화면에 연결하지 못했습니다.") }
        session.addInput(input)
        session.addOutput(output)
        await Task.detached { session.startRunning() }.value
        defer { Task.detached { session.stopRunning() } }
        // 첫 프레임은 연결 전환 중 화면일 수 있어 잠깐 더 받은 뒤 마지막 것을 쓴다.
        for _ in 0..<80 {
            if grabber.age > 0.7 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let png = grabber.png() else {
            throw AppError("iPhone 화면이 오지 않았습니다. 잠금이 풀려 있는지 확인해 주세요.")
        }
        return png
    }
}

private final class FrameGrabber: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    private var first: Date?

    /// 첫 프레임이 온 뒤 지난 시간. 아직 없으면 0.
    var age: TimeInterval { lock.lock(); defer { lock.unlock() }; return first.map { Date().timeIntervalSince($0) } ?? 0 }

    func captureOutput(_ o: AVCaptureOutput, didOutput s: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let b = CMSampleBufferGetImageBuffer(s) else { return }
        lock.lock(); buffer = b; first = first ?? Date(); lock.unlock()
    }

    func png() -> Data? {
        lock.lock(); let b = buffer; lock.unlock()
        guard let b else { return nil }
        return CIContext().pngRepresentation(of: CIImage(cvPixelBuffer: b), format: .RGBA8,
                                             colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }
}

final class IPhoneRecorder: NSObject, Recorder, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    private let d: Device
    private let session = AVCaptureSession()
    private let output = AVCaptureMovieFileOutput()
    private let file = Capture.tempFile("mov")
    private let (finished, finishedC) = AsyncStream<Error?>.makeStream()
    init(_ d: Device) { self.d = d }

    func start() async throws {
        let input = try await IPhoneScreen.input(d)
        guard session.canAddInput(input), session.canAddOutput(output) else { throw AppError("iPhone 화면에 연결하지 못했습니다.") }
        session.addInput(input)
        session.addOutput(output)
        await Task.detached { [session] in session.startRunning() }.value
        // 영상 연결이 살아나기 전에 녹화를 시작하면 예외가 난다.
        for _ in 0..<50 {
            if session.isRunning, output.connections.contains(where: { $0.isActive && $0.isEnabled }) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard output.connections.contains(where: { $0.isActive }) else {
            session.stopRunning()
            throw AppError("iPhone 화면이 오지 않았습니다. 잠금이 풀려 있는지 확인해 주세요.")
        }
        output.startRecording(to: file, recordingDelegate: self)
    }

    func fileOutput(_ o: AVCaptureFileOutput, didFinishRecordingTo url: URL, from c: [AVCaptureConnection], error: Error?) {
        finishedC.yield(error)
        finishedC.finish()
    }

    func stop() async throws -> URL {
        if output.isRecording { output.stopRecording() }
        var failure: Error?
        for await e in finished { failure = e }
        await Task.detached { [session] in session.stopRunning() }.value
        // 케이블이 빠지면 오류가 오지만 그때까지의 파일은 쓸 수 있다.
        if let t = try? await AVURLAsset(url: file).load(.duration), t.seconds > 0 { return file }
        throw failure ?? AppError("녹화된 내용이 없습니다.")
    }
}
