import AVKit
import DevDeckCore
import SwiftUI

struct CaptureResult: Identifiable {
    enum Kind { case image(Data, NSImage), video(URL) }
    let id = UUID()
    let device: Device
    let date = Date()
    let kind: Kind

    var fileName: String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        let ext: String
        switch kind { case .image: ext = "png"; case .video(let u): ext = u.pathExtension }
        return "\(device.name.replacingOccurrences(of: "/", with: "-"))_\(f.string(from: date)).\(ext)"
    }
}

@MainActor
final class CaptureModel: ObservableObject {
    struct Recording { let device: Device; let recorder: Recorder; let since: Date }
    @Published var busy: String?
    @Published var recording: Recording?
    @Published var result: CaptureResult?
    @Published var error: String?

    private static func hint(_ d: Device) -> String { d.platform == .iphone ? " (처음엔 10초 넘게 걸릴 수 있어요)" : "" }

    func screenshot(_ d: Device) {
        guard busy == nil else { return }
        busy = "\(d.name) 캡처 중…" + Self.hint(d)
        Task {
            defer { busy = nil }
            do {
                let png = try await Capture.screenshot(d)
                guard let image = NSImage(data: png) else { throw AppError("캡처한 이미지를 읽지 못했습니다.") }
                result = CaptureResult(device: d, kind: .image(png, image))
            } catch { self.error = error.localizedDescription }
        }
    }

    func toggleRecording(_ d: Device) {
        guard busy == nil else { return }
        if let r = recording {
            busy = "녹화 파일을 정리하는 중…"
            Task {
                defer { busy = nil }
                do { result = CaptureResult(device: r.device, kind: .video(try await r.recorder.stop())) }
                catch { self.error = error.localizedDescription }
                recording = nil
            }
        } else {
            busy = "녹화 준비 중…" + Self.hint(d)
            Task {
                defer { busy = nil }
                do {
                    let rec = Capture.recorder(for: d)
                    try await rec.start()
                    recording = Recording(device: d, recorder: rec, since: Date())
                } catch { self.error = error.localizedDescription }
            }
        }
    }
}

struct CaptureSheet: View {
    let result: CaptureResult
    @AppStorage("saveFolder") private var folder = NSHomeDirectory() + "/Desktop"
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var error: String?
    @State private var player: AVPlayer?

    var body: some View {
        VStack(spacing: 12) {
            Group {
                switch result.kind {
                case .image(_, let image):
                    Image(nsImage: image).resizable().scaledToFit()
                        .accessibilityLabel("캡처한 화면")
                case .video:
                    if let player { PlayerView(player: player) } else { Color.black }
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            HStack {
                Button("저장 위치: \((folder as NSString).lastPathComponent)") { chooseFolder() }.buttonStyle(.link)
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(copied ? "복사됨" : "클립보드에 복사") { copy() }.keyboardShortcut("c")
                Button("저장") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).frame(width: 560, height: 720)
        .onAppear { if case .video(let u) = result.kind { player = AVPlayer(url: u); player?.play() } }
        .onDisappear { player?.pause(); player = nil }
    }

    private func copy() {
        switch result.kind {
        case .image(let png, _): Clipboard.copy(png: png)
        case .video(let url):
            // 동영상은 파일로 복사되므로 붙여넣었을 때 알아볼 수 있는 이름을 준다.
            let named = url.deletingLastPathComponent().appendingPathComponent(result.fileName)
            if !FileManager.default.fileExists(atPath: named.path) { try? FileManager.default.linkItem(at: url, to: named) }
            Clipboard.copy(file: FileManager.default.fileExists(atPath: named.path) ? named : url)
        }
        copied = true
    }

    private func save() {
        let to = URL(fileURLWithPath: folder).appendingPathComponent(result.fileName)
        do {
            switch result.kind {
            case .image(let png, _): try png.write(to: to, options: .withoutOverwriting)
            case .video(let url): try FileManager.default.copyItem(at: url, to: to)
            }
            dismiss()
        } catch { self.error = "저장하지 못했습니다. \(error.localizedDescription)" }
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.directoryURL = URL(fileURLWithPath: folder)
        if p.runModal() == .OK, let u = p.url { folder = u.path }
    }
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .inline
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {}
}
